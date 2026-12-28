#!/usr/bin/env python3
"""Checkmk Local Check - Storage Health (Linux Unified Edition).

- Menghapus semua estimasi/prediksi umur (Est. Life / Est Max TBW)
- Menampilkan HDS Perf: XX% dan Write/Day: X.XX GB
- Memfilter ghost/removable/USB disk via /sys/block/ (removable==1 / size==0 / usb)
- Mendukung konversi unit SMART SATA: 32 MiB (VNMRX/VENOMRX/RX7/EYOTA),
  1 GB (V-GEN/APACER/CS900/PATRIOT/ADATA), dan 512B LBA standar
- Cache harian reset pukul 16:00 di ${CMK_CACHE_DIR:-$HOME/.cache/cmkagent}/cache_storage_health_v2.txt
"""

from datetime import datetime, timedelta
import glob
import os
import re
import shutil
import subprocess

CACHE_DIR = "${CMK_CACHE_DIR:-$HOME/.cache/cmkagent}"
CACHE_FILE = os.path.join(CACHE_DIR, "cache_storage_health_v2.txt")


def check_cache_valid():
    if not os.path.isfile(CACHE_FILE) or os.path.getsize(CACHE_FILE) < 10:
        return False
    now = datetime.now()
    cutoff_today = now.replace(hour=16, minute=0, second=0, microsecond=0)
    latest_schedule = (
        cutoff_today if now >= cutoff_today else cutoff_today - timedelta(days=1)
    )
    mtime = datetime.fromtimestamp(os.path.getmtime(CACHE_FILE))
    return mtime >= latest_schedule


def is_physical_internal_block(dev_name):
    sys_base = os.path.join("/sys/block", dev_name)
    try:
        with open(os.path.join(sys_base, "removable"), "r", encoding="utf-8") as f:
            if f.read().strip() == "1":
                return False
    except OSError:
        pass

    try:
        with open(os.path.join(sys_base, "size"), "r", encoding="utf-8") as f:
            sectors = int(f.read().strip() or "0")
            if sectors <= 0:
                return False
    except (OSError, ValueError):
        return False

    dev_link = os.path.join(sys_base, "device")
    if os.path.exists(dev_link):
        real_dev = os.path.realpath(dev_link).lower()
        if "/usb" in real_dev:
            return False

    return True


def get_block_devices():
    candidates = []
    for path in glob.glob("/sys/block/sd*") + glob.glob("/sys/block/nvme*n*"):
        name = os.path.basename(path)
        if is_physical_internal_block(name):
            candidates.append("/dev/" + name)
    return sorted(candidates)


def run_cmd(args, timeout=15):
    try:
        res = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
        )
        return res.stdout or ""
    except Exception:
        return ""


def get_hdsentinel_data():
    hds_bin = (
        shutil.which("hdsentinel")
        or shutil.which("HDSentinel")
        or (
            "/usr/local/bin/hdsentinel"
            if os.path.isfile("/usr/local/bin/hdsentinel")
            else None
        )
        or ("/usr/bin/hdsentinel" if os.path.isfile("/usr/bin/hdsentinel") else None)
    )
    hds_map = {}
    if not hds_bin:
        return hds_map

    out = run_cmd([hds_bin, "-dump"], timeout=20)
    if not out:
        return hds_map

    blocks = re.split(r"(?=HDD Device\s+\d+\s*:)", out)
    for blk in blocks:
        dev_match = re.search(r"HDD Device\s+\d+\s*:\s*(/dev/\S+)", blk)
        if not dev_match:
            continue
        dev_path = dev_match.group(1).strip()
        info = {}

        health_m = re.search(r"Health\s*:\s*(\d+)\s*%", blk)
        if health_m:
            info["health"] = int(health_m.group(1))

        perf_m = re.search(r"Performance\s*:\s*(\d+)\s*%", blk)
        if perf_m:
            info["perf"] = int(perf_m.group(1))

        temp_m = re.search(r"Temperature\s*:\s*(-?\d+)\s*[°C]", blk)
        if temp_m:
            info["temp"] = int(temp_m.group(1))

        poh_m = re.search(r"Power on time\s*:\s*(\d+)\s*days?,\s*(\d+)\s*hours?", blk)
        if poh_m:
            info["poh"] = int(poh_m.group(1)) * 24 + int(poh_m.group(2))
        else:
            poh_h = re.search(r"Power on time\s*:\s*(\d+)\s*hours?", blk)
            if poh_h:
                info["poh"] = int(poh_h.group(1))

        hds_map[dev_path] = info
    return hds_map


def run_smartctl(dev):
    out = run_cmd(["smartctl", "-i", "-H", "-A", dev], timeout=15)
    if "Device Model:" not in out and "Model Number:" not in out and "Product:" not in out:
        alt = run_cmd(["smartctl", "-d", "sat", "-i", "-H", "-A", dev], timeout=15)
        if "Device Model:" in alt or "Model Number:" in alt:
            return alt
    return out


def format_capacity_bracket(raw_out, dev):
    m = re.search(
        r"(?:User Capacity|Total NVM Capacity|Namespace \d+ Size/Capacity):\s*[\d,\.]+\s*(?:bytes\s+)?\[([^\]]+)\]",
        raw_out,
    )
    if m:
        cap_str = m.group(1).strip()
        num_m = re.match(r"([\d\.]+)\s*(TB|GB)", cap_str, re.IGNORECASE)
        if num_m:
            val = float(num_m.group(1))
            unit = num_m.group(2).upper()
            if unit == "TB":
                return f"{val:.1f} TB"
            return f"{round(val)} GB"
        return cap_str

    dev_name = os.path.basename(dev)
    try:
        with open(f"/sys/block/{dev_name}/size", "r", encoding="utf-8") as f:
            sectors = int(f.read().strip() or "0")
            bytes_val = sectors * 512
            gb = bytes_val / 1_000_000_000.0
            if gb >= 990:
                return f"{gb / 1000.0:.1f} TB"
            if gb > 0:
                return f"{round(gb)} GB"
    except (OSError, ValueError):
        pass
    return "Unknown"


def parse_int_clean(text):
    digits = re.sub(r"[^\d]", "", text or "")
    return int(digits) if digits else 0


def parse_smart_attr_table(raw_out):
    attrs = {}
    for line in raw_out.splitlines():
        m = re.match(
            r"^\s*(\d+)\s+(\S+)\s+0x[0-9a-fA-F]+\s+(\d+)\s+(\d+)\s+(\d+)\s+\S+\s+\S+\s+\S+\s+(.+)$",
            line,
        )
        if m:
            attr_id = int(m.group(1))
            attr_name = m.group(2)
            value = int(m.group(3))
            raw_field = m.group(6).strip()
            raw_first = raw_field.split()[0]
            raw_int = parse_int_clean(raw_first)
            attrs[attr_id] = {
                "name": attr_name,
                "value": value,
                "raw_int": raw_int,
                "raw_str": raw_field,
            }
    return attrs


def determine_status(health, temp, bad_sectors, smart_ok, is_hdd):
    if (
        not smart_ok
        or health <= 10
        or temp >= 70
        or (is_hdd and bad_sectors >= 50)
    ):
        return 2, "CRIT"
    if health <= 30 or temp >= 55 or (is_hdd and bad_sectors > 0):
        return 1, "WARN"
    return 0, "OK"


def parse_smartctl_output(raw_out, dev, hds_info=None):
    hds_info = hds_info or {}

    model = ""
    for pat in (
        r"Model Number:\s*(.+)",
        r"Device Model:\s*(.+)",
        r"Product:\s*(.+)",
    ):
        m = re.search(pat, raw_out)
        if m:
            model = m.group(1).strip()
            break
    if not model:
        model = os.path.basename(dev)

    clean_model = re.sub(r"[^A-Za-z0-9 _.-]", "_", model.strip())
    svc_name = f"Health_Storage ({clean_model})"

    cap_bracket = format_capacity_bracket(raw_out, dev)

    smart_status = "PASSED"
    smart_ok = True
    health_m = re.search(
        r"SMART (?:overall-health self-assessment test result|Health Status):\s*(.+)",
        raw_out,
    )
    if health_m:
        hs = health_m.group(1).strip().upper()
        if "PASSED" in hs or hs == "OK":
            smart_status = "PASSED"
            smart_ok = True
        else:
            smart_status = "FAILED"
            smart_ok = False

    is_nvme = bool(
        re.search(r"NVM Express|NVMe Version|Data Units Written:", raw_out, re.IGNORECASE)
        or "nvme" in os.path.basename(dev).lower()
    )

    rot_match = re.search(r"Rotation Rate:\s*(.+)", raw_out)
    rot_raw = rot_match.group(1).strip() if rot_match else ""
    is_ssd_sata = (not is_nvme) and (
        "Solid State Device" in rot_raw or "SSD" in model.upper() or rot_raw == ""
    )
    if rot_raw and re.search(r"\d+\s*rpm", rot_raw, re.IGNORECASE):
        is_ssd_sata = False

    temp = 0
    temp_m = re.search(r"Temperature:\s*(-?\d+)\s*Celsius", raw_out)
    if temp_m:
        temp = int(temp_m.group(1))

    poh = 0
    poh_m = re.search(r"Power On Hours:\s*([\d,\.]+)", raw_out)
    if poh_m:
        poh = parse_int_clean(poh_m.group(1))

    if is_nvme:
        pct_used = 0
        pct_m = re.search(r"Percentage Used:\s*(\d+)\s*%", raw_out)
        if pct_m:
            pct_used = int(pct_m.group(1))
        health = hds_info.get("health", max(0, 100 - pct_used))
        perf_pct = hds_info.get("perf", 100 if smart_ok else 0)
        if temp == 0 and "temp" in hds_info:
            temp = hds_info["temp"]
        if poh == 0 and "poh" in hds_info:
            poh = hds_info["poh"]

        read_tb = 0.0
        du_r = re.search(r"Data Units Read:\s*([\d,\.]+)", raw_out)
        if du_r:
            read_tb = (parse_int_clean(du_r.group(1)) * 512000.0) / 1_000_000_000_000.0

        write_tb = 0.0
        du_w = re.search(r"Data Units Written:\s*([\d,\.]+)", raw_out)
        if du_w:
            write_tb = (parse_int_clean(du_w.group(1)) * 512000.0) / 1_000_000_000_000.0

        write_day = 0.0
        if poh > 0 and write_tb > 0:
            days = max(poh / 24.0, 1.0)
            write_day = (write_tb * 1000.0) / days

        status_code, status_word = determine_status(health, temp, 0, smart_ok, False)
        return (
            f'{status_code} "{svc_name}" health={health}%|temp={temp} '
            f"Status : {status_word} | Type: NVME ({cap_bracket}) | Health: {health}% | "
            f"HDS Perf: {perf_pct}% | Status: {smart_status} | Temp: {temp}C | "
            f"Read: {read_tb:.1f} TB | Written: {write_tb:.1f} TB | Write/Day: {write_day:.2f} GB"
        )

    attrs = parse_smart_attr_table(raw_out)
    if poh == 0 and 9 in attrs:
        poh = attrs[9]["raw_int"]
    if temp == 0:
        for tid in (194, 190):
            if tid in attrs:
                temp_str = attrs[tid]["raw_str"].split()[0]
                t_val = parse_int_clean(temp_str)
                if 0 < t_val < 120:
                    temp = t_val
                    break

    if temp == 0 and "temp" in hds_info:
        temp = hds_info["temp"]
    if poh == 0 and "poh" in hds_info:
        poh = hds_info["poh"]

    if not is_ssd_sata:
        # HDD (Mekanik)
        reallocated = attrs.get(5, {}).get("raw_int", 0)
        pending = attrs.get(197, {}).get("raw_int", 0)
        uncorr = attrs.get(198, {}).get("raw_int", 0)
        bad_total = reallocated + pending + uncorr

        default_health = max(0, 100 - min(bad_total * 2, 100)) if smart_ok else 0
        health = hds_info.get("health", default_health)
        default_perf = max(0, 100 - min(bad_total * 2, 100)) if smart_ok else 0
        perf_pct = hds_info.get("perf", default_perf)
        rot_clean = (
            rot_raw.replace(" ", "").replace("RPM", "rpm") if rot_raw else "7200rpm"
        )

        remark = "Kondisi Sehat (0 Bad Sector)"
        if not smart_ok:
            remark = f"SMART Failed ({bad_total} Bad Sector)"
        elif bad_total > 0:
            remark = f"Waspada: {reallocated} Reallocated / {pending} Pending Sector"

        status_code, status_word = determine_status(
            health, temp, bad_total, smart_ok, True
        )
        return (
            f'{status_code} "{svc_name}" health={health}%|temp={temp}|bad_sectors={reallocated} '
            f"Status : {status_word} | Type: HDD (Mekanik) ({cap_bracket}) | Health: {health}% | "
            f"HDS Perf: {perf_pct}% | Status: {smart_status} | Temp: {temp}C | "
            f"Rotation: {rot_clean} | Bad Sector: {reallocated} | POH: {poh} Jam | Remark: {remark}"
        )

    # SSD SATA
    health = 100 if smart_ok else 0
    for hid in (231, 232, 233, 202, 177, 169):
        if hid in attrs and 0 < attrs[hid]["value"] <= 100:
            health = attrs[hid]["value"]
            break
    if "health" in hds_info:
        health = hds_info["health"]

    perf_pct = hds_info.get("perf", 100 if smart_ok else 0)

    model_upper = model.upper()
    if any(b in model_upper for b in ("VNMRX", "VENOMRX", "RX7", "EYOTA")):
        default_unit = 33554432.0  # 32 MiB verified on controller
    elif any(
        b in model_upper for b in ("V-GEN", "VGEN", "APACER", "CS900", "PATRIOT", "ADATA")
    ):
        default_unit = 1_000_000_000.0  # 1 GB
    else:
        default_unit = 512.0  # Standard 512B LBA

    def resolve_sata_tb(attr_ids):
        for aid in attr_ids:
            if aid not in attrs:
                continue
            name_u = attrs[aid]["name"].upper()
            raw_val = attrs[aid]["raw_int"]
            if "32MIB" in name_u:
                unit = 33554432.0
            elif "GIB" in name_u:
                unit = 1073741824.0
            elif "GB" in name_u:
                unit = 1_000_000_000.0
            else:
                unit = default_unit
            return (raw_val * unit) / 1_000_000_000_000.0
        return 0.0

    read_tb = resolve_sata_tb((242,))
    write_tb = resolve_sata_tb((241, 246))

    write_day = 0.0
    if poh > 0 and write_tb > 0:
        days = max(poh / 24.0, 1.0)
        write_day = (write_tb * 1000.0) / days

    status_code, status_word = determine_status(health, temp, 0, smart_ok, False)
    return (
        f'{status_code} "{svc_name}" health={health}%|temp={temp} '
        f"Status : {status_word} | Type: SSD Sata ({cap_bracket}) | Health: {health}% | "
        f"HDS Perf: {perf_pct}% | Status: {smart_status} | Temp: {temp}C | "
        f"Read: {read_tb:.2f} TB | Written: {write_tb:.2f} TB | Write/Day: {write_day:.2f} GB"
    )


def main():
    if check_cache_valid():
        try:
            with open(CACHE_FILE, "r", encoding="utf-8") as f:
                cached = f.read()
                if cached.strip():
                    print(cached, end="")
                    return
        except OSError:
            pass

    if not shutil.which("smartctl"):
        print('3 "Health_Storage" - UNKNOWN: smartctl tidak ditemukan.')
        return

    devices = get_block_devices()
    if not devices:
        print('0 "Health_Storage" - Status : OK | Tidak ada drive fisik internal terdeteksi.')
        return

    hds_map = get_hdsentinel_data()
    results = []
    seen_serials = set()

    for dev in devices:
        raw_out = run_smartctl(dev)
        if not raw_out:
            continue
        if "Transport protocol: USB" in raw_out or "USB bridge" in raw_out:
            continue
        if (
            "Device Model:" not in raw_out
            and "Model Number:" not in raw_out
            and "Product:" not in raw_out
        ):
            continue

        ser_m = re.search(r"Serial Number:\s*(\S+)", raw_out)
        if ser_m:
            serial_key = ser_m.group(1).strip()
            if serial_key in seen_serials:
                continue
            seen_serials.add(serial_key)

        try:
            hds_dev_info = hds_map.get(dev) or hds_map.get(re.sub(r"n\d+$", "", dev))
            results.append(parse_smartctl_output(raw_out, dev, hds_info=hds_dev_info))
        except Exception as exc:
            results.append(
                f'3 "Health_Storage ({os.path.basename(dev)})" - UNKNOWN: Error parsing: {exc}'
            )

    if not results:
        print('0 "Health_Storage" - Status : OK | Tidak ada drive SMART internal terdeteksi.')
        return

    output_text = "\n".join(results) + "\n"
    print(output_text, end="")

    try:
        os.makedirs(CACHE_DIR, exist_ok=True)
        with open(CACHE_FILE, "w", encoding="utf-8") as f:
            f.write(output_text)
    except OSError:
        pass


if __name__ == "__main__":
    main()
