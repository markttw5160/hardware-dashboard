#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""皓天科技 · 硬件仪表 —— Mac 采集端

在 Mac 上跑这个小程序，它会在 http://本机IP:8085/data.json 提供与
LibreHardwareMonitor 同用途的硬件数据，阅星曈上的「硬件仪表」填上这个
IP 就能显示。

只依赖 macOS 自带的命令，不用安装任何东西：
    python3 mac_hw_server.py            # 默认端口 8085
    PORT=9000 python3 mac_hw_server.py  # 换端口

可选：装了 psutil（pip3 install psutil）读数更准、更省 CPU；
装了 iStats（gem install iStats）可以读到 CPU 温度。
读不到的项目（例如 Apple 芯片的 GPU 温度、显存）不会瞎编，仪表上显示 --。
"""

import json
import os
import re
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("PORT", "8085"))
CACHE_SEC = 2.0

try:
    import psutil
except Exception:                                   # 没有也能跑
    psutil = None


# ── 取数的小工具 ──────────────────────────────────────────────────────────

def sh(args, timeout=6):
    try:
        out = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return out.stdout or ""
    except Exception:
        return ""


def cpu_model():
    for key in ("machdep.cpu.brand_string", "hw.model"):
        value = sh(["sysctl", "-n", key]).strip()
        if value:
            return value
    return "Mac"


def host_name():
    return sh(["scutil", "--get", "ComputerName"]).strip() or "Mac"


def cpu_load_pct():
    if psutil is not None:
        try:
            return round(float(psutil.cpu_percent(interval=0.2)), 1)
        except Exception:
            pass
    # 两次采样：top 第一段是从开机累计的，第二段才是最近一秒。
    out = sh(["top", "-l", "2", "-n", "0", "-s", "1"], timeout=8)
    matches = re.findall(r"CPU usage:\s*([\d.]+)% user,\s*([\d.]+)% sys", out)
    if not matches:
        return None
    user, sys_ = matches[-1]
    return round(min(100.0, float(user) + float(sys_)), 1)


def memory():
    total = None
    if psutil is not None:
        try:
            vm = psutil.virtual_memory()
            total = vm.total / (1024 * 1024)
            return {"used_mb": round(vm.used / (1024 * 1024), 1),
                    "total_mb": round(total, 1),
                    "avail_mb": round(vm.available / (1024 * 1024), 1)}
        except Exception:
            total = None
    try:
        total = int(sh(["sysctl", "-n", "hw.memsize"]).strip()) / (1024 * 1024)
    except Exception:
        return {}
    out = sh(["vm_stat"])
    page_size = 4096
    found = re.search(r"page size of (\d+) bytes", out)
    if found:
        page_size = int(found.group(1))
    pages = {}
    for line in out.splitlines():
        hit = re.match(r'"?([A-Za-z ]+)"?:\s+(\d+)\.', line)
        if hit:
            pages[hit.group(1).strip().lower()] = int(hit.group(2))
    if not pages:
        return {"total_mb": round(total, 1)}
    free = (pages.get("pages free", 0) + pages.get("pages inactive", 0)
            + pages.get("pages speculative", 0))
    avail_mb = free * page_size / (1024 * 1024)
    return {"used_mb": round(max(0.0, total - avail_mb), 1),
            "total_mb": round(total, 1),
            "avail_mb": round(avail_mb, 1)}


def cpu_temp():
    """只有装了 iStats 或 osx-cpu-temp 才取得到；取不到就不报这项。"""
    for cmd, pattern in (
        (["istats", "cpu", "temp", "-n", "1"], r"([\d.]+)"),
        (["osx-cpu-temp"], r"([\d.]+)"),
    ):
        out = sh(cmd, timeout=4).strip()
        found = re.search(pattern, out)
        if found:
            try:
                value = float(found.group(1))
                if -40 <= value <= 200:
                    return round(value, 1)
            except Exception:
                pass
    return None


def gpu_info():
    """Intel Mac 能读到型号与显存；Apple 芯片是统一内存，没有独立显存。"""
    out = sh(["system_profiler", "SPDisplaysDataType"], timeout=8)
    model = None
    vram = None
    hit = re.search(r"Chipset Model:\s*(.+)", out)
    if hit:
        model = hit.group(1).strip()
    if not model:
        hit = re.search(r"Graphics/Displays:(.+?)\n", out, re.S)
        if hit:
            model = hit.group(1).strip()
    hit = re.search(r"VRAM \(Total\):\s*(\d+)\s*MB", out)
    if hit:
        vram = int(hit.group(1))
    info = {}
    if model:
        info["model"] = model
    return info, vram


# 型号、主机名、显卡这些几乎不变，只在进程启动时取一次；
# system_profiler 很慢，每次都跑会让仪表请求超时。
_STATIC = {"at": 0.0, "host": None, "cpu_model": None, "gpu": {}, "vram": None}


def static_info():
    now = time.time()
    if now - _STATIC["at"] < 300 and _STATIC["host"]:
        return _STATIC
    gpu, vram = gpu_info()
    _STATIC.update({"at": now, "host": host_name(), "cpu_model": cpu_model(),
                    "gpu": gpu, "vram": vram})
    return _STATIC


def sample():
    base = static_info()
    cpu = {"model": base["cpu_model"]}
    load = cpu_load_pct()
    if load is not None:
        cpu["load_pct"] = load
    temp = cpu_temp()
    if temp is not None:
        cpu["temp_c"] = temp
    data = {"host": base["host"], "ts": int(time.time()), "cpu": cpu}
    if base["gpu"]:
        data["gpu"] = dict(base["gpu"])
    ram = memory()
    if ram:
        data["ram"] = ram
    if base["vram"]:
        # 只能拿到总显存，读不到占用时只报总量，仪表会显示占用为 --。
        data["vram"] = {"total_mb": base["vram"]}
    return data


# ── 缓存：连续请求不重复跑 top ────────────────────────────────────────────

_lock = threading.Lock()
_cache = {"at": 0.0, "body": b"{}"}


def payload():
    now = time.time()
    with _lock:
        if now - _cache["at"] < CACHE_SEC:
            return _cache["body"]
        body = json.dumps(sample(), ensure_ascii=False).encode("utf-8")
        _cache["at"], _cache["body"] = now, body
        return body


HELP = """<html><meta charset="utf-8"><body style="font-family:sans-serif;padding:24px">
<h2>皓天科技 · 硬件仪表</h2>
<p>采集端在运行。数据地址：<code>/data.json</code></p>
<p>在阅星曈的「硬件仪表」里打开菜单 → 连接设置，把 IP 填成这台 Mac 的局域网地址，
端口填 %d。</p>
</body></html>""" % PORT


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/", "/index.html"):
            body = HELP.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
        elif path in ("/data.json", "/data"):
            body = payload()
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
        else:
            body = b'{"error":"not found"}'
            self.send_response(404)
            self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        pass


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    # 开服前先在后台把型号/显卡这类慢速信息取一次，第一个请求就不用等。
    threading.Thread(target=static_info, daemon=True).start()
    print("皓天科技 · 硬件仪表 采集端已启动")
    print("  数据地址：http://%s:%d/data.json" % (host_name(), PORT))
    print("  局域网内其他设备都可以访问；按 Ctrl+C 停止。")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止。")
