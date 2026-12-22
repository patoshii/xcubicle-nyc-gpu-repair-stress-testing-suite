#!/usr/bin/env bash
set -e

# ==========================================
# API KEYS FOR CRASH ANALYSIS (Optional)
# Paste your key(s) inside the empty quotes
# ==========================================
[ -z "${GEMINI_API_KEY:-}" ] && export GEMINI_API_KEY=""
[ -z "${XAI_API_KEY:-}" ]    && export XAI_API_KEY=""
[ -z "${OPENAI_API_KEY:-}" ] && export OPENAI_API_KEY=""

SCRIPT_PATH="$(realpath "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
LOGO_URL="https://xcubicle.com/sites/default/files/logo%5B1%5D.png"
LOGO_CACHE="$HOME/.cache/xcubicle_logo.png"

# ==========================================
# BUILT-IN CRASH MONITOR & AI DIAGNOSIS
# (Invoked automatically inside tmux pane)
# ==========================================
if [ "${1:-}" = "--watch-logs" ] || [ "${1:-}" = "--test-crash" ]; then
  COOLDOWN_SECS=60
  LAST_TRIGGER=0

  # Play xcubicle logo animation filling the entire crash monitor pane
  if [ "${1:-}" = "--watch-logs" ] && [ -s "$LOGO_CACHE" ]; then
    python3 - "$LOGO_CACHE" << 'ANIMEOF' || true
import sys, time, shutil
from PIL import Image

time.sleep(0.25)

img = Image.open(sys.argv[1]).convert("RGBA")
w, h = img.size
px = img.load()
col_has_ink = []
for x in range(w):
    ink = False
    for y in range(h):
        r, g, b, a = px[x, y]
        if a > 30 and not (r > 245 and g > 245 and b > 245):
            ink = True
            break
    col_has_ink.append(ink)

start_x = next((i for i, v in enumerate(col_has_ink) if v), 0)
end_x = w
gap = 0
for x in range(start_x, w):
    if not col_has_ink[x]:
        gap += 1
        if gap >= max(4, w // 40):
            end_x = x - gap + 1
            break
    else:
        gap = 0

icon = img.crop((start_x, 0, end_x, h))
bbox = icon.getbbox()
if bbox:
    icon = icon.crop(bbox)

chars = " .:-=+*#%@"

def render_frame(scale):
    term_w, term_h = shutil.get_terminal_size((80, 24))
    out_w = max(4, int(term_w * scale))
    out_h = max(4, int((term_h - 1) * scale))

    small = icon.resize((out_w, out_h), Image.Resampling.LANCZOS)
    spx = small.load()
    pad_top = max(0, (term_h - 1 - out_h) // 2)
    pad_left = max(0, (term_w - out_w) // 2)

    lines = ["\033[2J\033[H"] + [""] * pad_top
    for y in range(out_h):
        row = [" " * pad_left]
        for x in range(out_w):
            r, g, b, a = spx[x, y]
            if a < 40 or (r > 245 and g > 245 and b > 245):
                row.append(" ")
            else:
                lum = int(0.299 * r + 0.587 * g + 0.114 * b)
                ch = chars[min(len(chars) - 1, max(2, lum * len(chars) // 256))]
                row.append(f"\033[38;2;{r};{g};{b}m{ch}\033[0m")
        lines.append("".join(row))
    sys.stdout.write("\n".join(lines))
    sys.stdout.flush()

sys.stdout.write("\033[?25l")
try:
    for s in [0.25, 0.45, 0.65, 0.85, 1.0]:
        render_frame(s)
        time.sleep(0.14)
    time.sleep(0.65)
finally:
    sys.stdout.write("\033[?25h\033[2J\033[H")
    sys.stdout.flush()
ANIMEOF
  fi

  RAW_GPU=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n 1 || echo "gpu")
  GPU_UUID=$(nvidia-smi --query-gpu=uuid --format=csv,noheader 2>/dev/null | head -n 1 | tr -d '[:space:]' || echo "UNKNOWN-UUID")
  UUID_SHORT=$(echo "$GPU_UUID" | awk -F'-' '{print $NF}')
  [ -z "$UUID_SHORT" ] && UUID_SHORT="nouuid"
  GPU_SLUG=$(echo "$RAW_GPU" | tr '[:upper:]' '[:lower:]' | sed -E 's/geforce|rtx|gtx|quadro|tesla//g; s/[^a-z0-9]//g')
  [ -z "$GPU_SLUG" ] && GPU_SLUG="gpu"

  echo -e "\033[1;37;41m === XCUBICLE gpu test toolset === \033[0m"
  echo -e "\033[1;37mGPU:\033[0m $RAW_GPU  |  \033[1;37mUUID:\033[0m \033[0;36m$GPU_UUID\033[0m"
  echo -e "\033[1;37mKEY:\033[0m \033[1;33mXid 79\033[0m=Bus/PSU | \033[1;35mXid 13/31\033[0m=VRAM/CUDA | \033[1;31mXid 48/95\033[0m=Bad VRAM | \033[1;36mXid 109\033[0m=Timeout | \033[1;32mOOM\033[0m=RAM"
  echo -e "\033[0;90mAuto-Log: $SCRIPT_DIR/YYYYMMDD-${GPU_SLUG}-${UUID_SHORT}-error.log\033[0m"
  echo "----------------------------------------------------------------------------------------"

  analyze_with_llm() {
    local logfile="$1"
    python3 - "$logfile" << 'PYEOF'
import os, sys, json, urllib.request

log_path = sys.argv[1]
with open(log_path, "r", errors="replace") as f:
    log_text = f.read()[-4000:]

prompt = (
    "You are a Linux/NVIDIA GPU hardware diagnostic expert. "
    "Analyze this crash log and GPU telemetry snippet. "
    "In 4 concise bullet points, state: 1) Most likely root cause, "
    "2) Whether it is hardware (VRAM/PSU/thermal) or software, "
    "3) Exact next troubleshooting step.\n\n" + log_text
)

def post_json(url, payload, headers):
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", **headers},
        method="POST"
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8"))

answer = None
provider = None

try:
    if os.environ.get("GEMINI_API_KEY"):
        provider = "Gemini"
        key = os.environ["GEMINI_API_KEY"]
        url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key={key}"
        res = post_json(url, {"contents": [{"parts": [{"text": prompt}]}]}, {})
        answer = res["candidates"][0]["content"]["parts"][0]["text"]

    elif os.environ.get("XAI_API_KEY"):
        provider = "Grok"
        res = post_json(
            "https://api.x.ai/v1/chat/completions",
            {"model": "grok-3-mini", "messages": [{"role": "user", "content": prompt}]},
            {"Authorization": f"Bearer {os.environ['XAI_API_KEY']}"}
        )
        answer = res["choices"][0]["message"]["content"]

    elif os.environ.get("OPENAI_API_KEY"):
        provider = "OpenAI"
        res = post_json(
            "https://api.openai.com/v1/chat/completions",
            {"model": "gpt-4o-mini", "messages": [{"role": "user", "content": prompt}]},
            {"Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}"}
        )
        answer = res["choices"][0]["message"]["content"]
except Exception as e:
    print(f"  [AI Analysis failed ({provider}): {e}]")
    sys.exit(0)

if answer:
    print(f"\n\033[1;36m=== {provider} CRASH DIAGNOSIS ===\033[0m")
    print(answer.strip())
    print("\033[1;36m=================================\033[0m\n")
    with open(log_path, "a") as f:
        f.write(f"\n\n=== {provider} CRASH DIAGNOSIS ===\n{answer.strip()}\n")
else:
    print("  [No GEMINI_API_KEY / XAI_API_KEY / OPENAI_API_KEY set Ã¢Â€Â” log saved without AI diagnosis]")
PYEOF
  }

  handle_crash() {
    local crash_line="$1"
    local now date_str logfile
    now=$(date +%s)
    date_str=$(date +%Y%m%d)
    logfile="${SCRIPT_DIR}/${date_str}-${GPU_SLUG}-${UUID_SHORT}-error.log"

    {
      echo "=========================================="
      echo "TIMESTAMP: $(date '+%Y-%m-%d %H:%M:%S')"
      echo "GPU: $RAW_GPU"
      echo "GPU UUID: $GPU_UUID"
      echo "TRIGGER LINE: $crash_line"
      echo "--- RECENT GPU TELEMETRY ---"
      tail -n 15 "$SCRIPT_DIR/gpu_telemetry.log" 2>/dev/null || echo "(No telemetry file found)"
      echo "--- RECENT KERNEL LOGS ---"
      journalctl -k -n 20 --no-pager 2>/dev/null || dmesg | tail -n 20 2>/dev/null || true
    } >> "$logfile"

    echo -e "  \033[1;32m-> [LOG SAVED] $logfile\033[0m"

    if (( now - LAST_TRIGGER >= COOLDOWN_SECS )); then
      LAST_TRIGGER=$now
      analyze_with_llm "$logfile" &
    fi
  }

  explain_errors() {
    while IFS= read -r line; do
      echo "$line"
      low=$(echo "$line" | tr '[:upper:]' '[:lower:]')
      is_critical=0

      if echo "$low" | grep -qE "xid.*[^0-9]79([^0-9]|$)"; then
        echo -e "  \033[1;33m-> [INFO] Xid 79 (GPU fell off bus): PSU transient spike, loose PCIe power/slot, or overheat.\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "xid.*[^0-9](13|31)([^0-9]|$)"; then
        echo -e "  \033[1;35m-> [INFO] Xid 13/31 (Illegal memory/MMU fault): Unstable VRAM/clock, bad GGUF, or CUDA bug.\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "xid.*[^0-9](48|95)([^0-9]|$)"; then
        echo -e "  \033[1;31m-> [INFO] Xid 48/95 (Uncorrectable memory error): Hardware VRAM chip fault.\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "xid.*[^0-9]109([^0-9]|$)"; then
        echo -e "  \033[1;36m-> [INFO] Xid 109 (Context Switch Timeout): GPU hung under load (unstable VRAM/core or power drop).\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "xid.*[^0-9](62|69|74)([^0-9]|$)"; then
        echo -e "  \033[1;33m-> [INFO] Xid 62/69/74 (Internal/NVLink/FB fault): GPU core hang or power delivery drop.\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "out of memory|oom-killer|killed process"; then
        echo -e "  \033[1;32m-> [INFO] Linux OOM Killer: System RAM + Swap ran out (not GPU VRAM).\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "thermal|throttl|overtemp"; then
        echo -e "  \033[1;33m-> [INFO] Thermal Event: GPU core or GDDR6X memory hit thermal limit.\033[0m"
        is_critical=1
      elif echo "$low" | grep -qE "pcie.*(error|aer|corr|uncorr|bus)"; then
        echo -e "  \033[1;33m-> [INFO] PCIe Bus Error: Reseat GPU, check riser cable, or check PSU cables.\033[0m"
        is_critical=1
      fi

      if [ "$is_critical" -eq 1 ]; then
        handle_crash "$line"
      fi
    done
  }

  if [ "$1" = "--test-crash" ]; then
    echo "NVRM: Xid (PCI:0000:01:00): 79, pid='<unknown>', GPU has fallen off the bus." | explain_errors
    wait
    exit 0
  fi

  if journalctl -k -n 1 >/dev/null 2>&1; then
    echo "[Active via journalctl -k -f]"
    journalctl -k -n 50 -f | grep --line-buffered -iE "nvidia|nvrm|xid|oom|killed process|pcie|thermal" | explain_errors
  else
    echo "[Permission needed Ã¢Â€Â” enter sudo password for dmesg]"
    sudo dmesg -wT | grep --line-buffered -iE "nvidia|nvrm|xid|oom|killed process|pcie|thermal" | explain_errors
  fi
  exit 0
fi

# ==========================================
# CONFIGURATION & PATHS
# ==========================================
LLAMA_BIN="$HOME/llama.cpp/build/bin/llama-server"
MEMTEST_BIN="$SCRIPT_DIR/memtest_vulkan"
MEMTEST_URL="https://github.com/GpuZelenograd/memtest_vulkan/releases/download/v0.5.0/memtest_vulkan-v0.5.0_DesktopLinux_X86_64.tar.xz"
GPUBURN_DIR="$SCRIPT_DIR/gpu-burn"
GRAVITYMARK_DIR="$SCRIPT_DIR/GravityMark"
FURMARK_DIR="$SCRIPT_DIR/FurMark"
CUDAMEMTEST_DIR="$SCRIPT_DIR/cuda_memtest"
MCP_CONFIG="$SCRIPT_DIR/llama_mcp.json"
SESSION="llm-monitor"

# Preserve GUI display variables & force NVIDIA rendering for graphical benchmarks
GUI_ENV="DISPLAY=${DISPLAY:-:0}"
[ -n "${WAYLAND_DISPLAY:-}" ] && GUI_ENV="$GUI_ENV WAYLAND_DISPLAY=$WAYLAND_DISPLAY"
[ -n "${XAUTHORITY:-}" ] && GUI_ENV="$GUI_ENV XAUTHORITY=$XAUTHORITY"
NVIDIA_RENDER_ENV="__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/nvidia_icd.json VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"

# ==========================================
# 1. PREFLIGHT SOFTWARE & DRIVER CHECKS
# ==========================================
if ! command -v nvidia-smi >/dev/null 2>&1 || ! nvidia-smi >/dev/null 2>&1; then
  echo "ERROR: nvidia-smi failed. Your NVIDIA driver is not loaded or not communicating."
  exit 1
fi

MISSING_PKGS=()
command -v tmux    >/dev/null 2>&1 || MISSING_PKGS+=("tmux")
command -v python3 >/dev/null 2>&1 || MISSING_PKGS+=("python3")
command -v curl    >/dev/null 2>&1 || MISSING_PKGS+=("curl")
command -v xz      >/dev/null 2>&1 || MISSING_PKGS+=("xz-utils")
dpkg -s libvulkan1  >/dev/null 2>&1 || MISSING_PKGS+=("libvulkan1")
dpkg -s python3-pil >/dev/null 2>&1 || MISSING_PKGS+=("python3-pil")

if [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
  echo "Missing required packages: ${MISSING_PKGS[*]}"
  read -rp "Install them now via apt? [Y/n]: " INSTALL_DEPS
  if [[ ! "$INSTALL_DEPS" =~ ^[Nn]$ ]]; then
    sudo apt update && sudo apt install -y "${MISSING_PKGS[@]}"
  else
    echo "Please install them first: sudo apt install -y ${MISSING_PKGS[*]}"
    exit 1
  fi
fi

# Cache logo silently for the crash monitor pane
mkdir -p "$HOME/.cache"
if [ ! -s "$LOGO_CACHE" ]; then
  curl -fsSL "$LOGO_URL" -o "$LOGO_CACHE" 2>/dev/null || true
fi

# Shared monitoring commands (Scrolling White/Black GPU monitor + Built-in Crash Monitor)
GPU_CMD="printf '%-12s %-10s %-10s %-18s %-10s\n' 'TIME' 'POWER' 'GPU_TEMP' 'VRAM_USED/TOTAL' 'MEM_TEMP'; nvidia-smi --query-gpu=timestamp,power.draw,temperature.gpu,memory.used,memory.total,temperature.memory --format=csv,noheader -l 1 | tee -a '$SCRIPT_DIR/gpu_telemetry.log' | while IFS=',' read -r ts pwr gtemp mused mtotal mtemp; do printf '%-12s %-10s %-10s %-18s %-10s\n' \"\${ts:11:8}\" \"\${pwr# }\" \"\${gtemp# } C\" \"\${mused# } / \${mtotal# }\" \"\${mtemp# }\"; done"

LOG_CMD="'$SCRIPT_PATH' --watch-logs"

# Helper to configure tmux panes consistently (hide bottom taskbar + 3/4 crash monitor)
setup_right_panes() {
  local left_pane="$1"
  tmux set-option -t "$SESSION" status off
  PANE_GPU=$(tmux split-window -h -P -F "#{pane_id}" -t "$left_pane" "$GPU_CMD")
  tmux select-pane -t "$PANE_GPU" -P 'fg=black,bg=white'
  tmux split-window -v -l 75% -t "$PANE_GPU" "$LOG_CMD"
}

# Cleanup helper so Ctrl+C or completion returns cleanly to the menu
RETURN_TRAP="trap 'echo \"\"; echo \"Stopping test and returning to menu...\"; sleep 0.5; tmux kill-session -t \"$SESSION\" 2>/dev/null' INT"
RETURN_END="echo ''; echo 'Test finished. Returning to menu in 2s...'; sleep 2; tmux kill-session -t '$SESSION' 2>/dev/null"

# ==========================================
# 2. MAIN MENU LOOP
# ==========================================
while true; do
  clear
  GPU_UUID=$(nvidia-smi --query-gpu=uuid --format=csv,noheader 2>/dev/null | head -n 1 | tr -d '[:space:]' || echo "UNKNOWN-UUID")

  echo "================================================"
  echo "   XCUBICLE GPU stress test tools suite V1.0"
  echo "================================================"
  echo -e "\033[1;36mGPU Unique ID (UUID):\033[0m $GPU_UUID"
  echo ""

  echo -e "\033[1;32m=== GPU HARDWARE (lspci) ===\033[0m"
  echo -en "\033[0;32m"
  lspci | grep -iE "vga|3d|display"
  echo -en "\033[0m"
  echo ""

  echo -en "\033[0;33m"
  nvidia-smi
  echo -en "\033[0m"
  echo ""

  echo -e "\033[1;37;44m Select Test / Launch Mode: \033[0m"
  echo -e "  \033[1;33m1)\033[0m \033[1;37mLLM Server \033[0;90m+ Live GPU/Crash Monitor + Stress Test\033[0m"
  echo -e "  \033[1;33m2)\033[0m \033[1;37mVRAM Hardware Integrity Test (memtest_vulkan) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;33m3)\033[0m \033[1;37mFull GPU Stress Test (gpu_burn Tensor Core + 95% VRAM) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;33m4)\033[0m \033[1;37mGravityMark 3D GPU Stress Test (Visible Vulkan Window) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;33m5)\033[0m \033[1;37mPhoronix Test Suite (Visible GPU Benchmarks) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;33m6)\033[0m \033[1;37mFurMark 2 GPU Stress Test (Visible NVIDIA Window) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;33m7)\033[0m \033[1;37mCUDA VRAM Stress Test (cuda-memtest) \033[0;90m+ Live GPU/Crash Monitor\033[0m"
  echo -e "  \033[1;31m0) Exit\033[0m"
  echo ""
  read -rp "Choose mode [0-7]: " MODE

  if [ "$MODE" = "0" ]; then
    echo "Exiting XCUBICLE GPU stress test tools suite."
    exit 0
  fi

  # --- MODE 2: MEMTEST_VULKAN ---
  if [ "$MODE" = "2" ]; then
    if [ ! -x "$MEMTEST_BIN" ]; then
      echo "Downloading memtest_vulkan v0.5.0 for Linux x86_64..."
      TMP_DIR=$(mktemp -d)
      curl -fL "$MEMTEST_URL" -o "$TMP_DIR/memtest_vulkan.tar.xz"
      tar -xf "$TMP_DIR/memtest_vulkan.tar.xz" -C "$TMP_DIR"
      mv "$TMP_DIR/memtest_vulkan" "$MEMTEST_BIN"
      chmod +x "$MEMTEST_BIN"
      rm -rf "$TMP_DIR"
      echo "Installed memtest_vulkan to $MEMTEST_BIN"
    fi

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    MEMTEST_CMD="$RETURN_TRAP; echo '=== MEMTEST_VULKAN VRAM INTEGRITY TEST ==='; echo 'Press Ctrl+C at any time to stop and return to menu.'; echo ''; '$MEMTEST_BIN'; $RETURN_END"

    PANE_TEST=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "VRAM-TEST" "$MEMTEST_CMD")
    setup_right_panes "$PANE_TEST"

    tmux select-pane -t "$PANE_TEST"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  # --- MODE 3: GPU_BURN ---
  if [ "$MODE" = "3" ]; then
    BURN_PKGS=()
    command -v git  >/dev/null 2>&1 || BURN_PKGS+=("git")
    command -v make >/dev/null 2>&1 || BURN_PKGS+=("build-essential")
    command -v nvcc >/dev/null 2>&1 || BURN_PKGS+=("nvidia-cuda-toolkit")

    if [ "${#BURN_PKGS[@]}" -gt 0 ]; then
      echo "gpu_burn requires: ${BURN_PKGS[*]}"
      read -rp "Install them now via apt? [Y/n]: " INSTALL_BURN
      if [[ ! "$INSTALL_BURN" =~ ^[Nn]$ ]]; then
        sudo apt update && sudo apt install -y "${BURN_PKGS[@]}"
      else
        echo "Cannot build gpu_burn without: ${BURN_PKGS[*]}"
        sleep 2; continue
      fi
    fi

    if [ ! -x "$GPUBURN_DIR/gpu_burn" ] || [ ! -f "$GPUBURN_DIR/compare.fatbin" ]; then
      echo "Cloning and building wilicc/gpu-burn in $GPUBURN_DIR..."
      [ -d "$GPUBURN_DIR" ] || git clone https://github.com/wilicc/gpu-burn.git "$GPUBURN_DIR"
      CUDA_PREFIX="/usr/local/cuda"
      [ -d "$CUDA_PREFIX" ] || CUDA_PREFIX="/usr"
      (cd "$GPUBURN_DIR" && make clean && make CUDAPATH="$CUDA_PREFIX" COMPUTE=86)
    fi

    echo ""
    read -rp "Enter gpu_burn duration in seconds [default: 300]: " BURN_SECS
    BURN_SECS="${BURN_SECS:-300}"
    if ! [[ "$BURN_SECS" =~ ^[0-9]+$ ]]; then
      echo "Invalid duration."; sleep 1.5; continue
    fi

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    BURN_CMD="$RETURN_TRAP; cd '$GPUBURN_DIR' && echo '=== GPU_BURN FULL STRESS TEST (Tensor Cores + 95% VRAM for ${BURN_SECS}s) ===' && echo 'Press Ctrl+C to stop and return to menu.' && echo '' && ./gpu_burn -tc -m 95% $BURN_SECS; $RETURN_END"

    PANE_BURN=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "GPU-BURN" "$BURN_CMD")
    setup_right_panes "$PANE_BURN"

    tmux select-pane -t "$PANE_BURN"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  # --- MODE 4: GRAVITYMARK ---
  if [ "$MODE" = "4" ]; then
    GM_BIN=$(find "$GRAVITYMARK_DIR" /opt/GravityMark "$HOME/GravityMark"* -maxdepth 3 -type f -name "GravityMark.x64" 2>/dev/null | head -n 1 || true)

    if [ -z "$GM_BIN" ]; then
      echo "GravityMark not found. Downloading latest Linux x86_64 installer..."
      GM_URL=$(curl -fsSL "https://gravitymark.tellusim.com/" | grep -oE 'https://tellusim\.com/download/GravityMark_[0-9.]+(_x64)?\.run' | head -n 1 || true)
      GM_URL="${GM_URL:-https://tellusim.com/download/GravityMark_1.89.run}"
      TMP_GM=$(mktemp -d)
      curl -fL "$GM_URL" -o "$TMP_GM/GravityMark.run"
      chmod +x "$TMP_GM/GravityMark.run"
      mkdir -p "$GRAVITYMARK_DIR"
      echo "Installing GravityMark into $GRAVITYMARK_DIR..."
      "$TMP_GM/GravityMark.run" --noexec --target "$GRAVITYMARK_DIR" || "$TMP_GM/GravityMark.run" --target "$GRAVITYMARK_DIR"
      rm -rf "$TMP_GM"
      GM_BIN=$(find "$GRAVITYMARK_DIR" -maxdepth 3 -type f -name "GravityMark.x64" 2>/dev/null | head -n 1 || true)
    fi

    if [ -z "$GM_BIN" ] || [ ! -x "$GM_BIN" ]; then
      echo "ERROR: Could not locate GravityMark.x64 after installation."; sleep 2; continue
    fi

    GM_DIR=$(dirname "$GM_BIN")
    echo ""
    echo "GravityMark Mode:"
    echo "  1) Continuous Stress Test (1920x1080 Windowed, Vulkan, Ray Tracing ON)"
    echo "  2) Standard Benchmark Run (1920x1080 Windowed, Vulkan)"
    read -rp "Choose GravityMark option [1-2, default 1]: " GM_OPT
    GM_OPT="${GM_OPT:-1}"

    if [ "$GM_OPT" = "2" ]; then
      GM_ARGS="-vk -w 1920 -h 1080 -fs 0 -benchmark 1 -info 1"
    else
      GM_ARGS="-vk -w 1920 -h 1080 -fs 0 -raytracing 1 -benchmark 0 -info 1"
    fi

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    GM_CMD="$RETURN_TRAP; cd '$GM_DIR' && echo '=== GRAVITYMARK GPU STRESS TEST (VISIBLE WINDOW) ===' && echo 'Close the GravityMark window or press Ctrl+C to return to menu.' && echo '' && env $GUI_ENV $NVIDIA_RENDER_ENV ./GravityMark.x64 $GM_ARGS; $RETURN_END"

    PANE_GM=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "GRAVITYMARK" "$GM_CMD")
    setup_right_panes "$PANE_GM"

    tmux select-pane -t "$PANE_GM"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  # --- MODE 5: PHORONIX TEST SUITE ---
  if [ "$MODE" = "5" ]; then
    if ! command -v phoronix-test-suite >/dev/null 2>&1; then
      echo "Phoronix Test Suite is not installed."
      read -rp "Install phoronix-test-suite now from GitHub? [Y/n]: " INSTALL_PTS
      if [[ ! "$INSTALL_PTS" =~ ^[Nn]$ ]]; then
        sudo apt update && sudo apt install -y git php-cli php-xml php-curl unzip
        git clone --depth 1 https://github.com/phoronix-test-suite/phoronix-test-suite.git /tmp/pts
        (cd /tmp/pts && sudo ./install-sh)
        rm -rf /tmp/pts
      else
        echo "Please install phoronix-test-suite first."; sleep 2; continue
      fi
    fi

    echo ""
    echo "Select a visible GPU benchmark to run in Phoronix Test Suite:"
    echo "  1) pts/vkmark         (Vulkan 3D graphics benchmark Ã¢Â€Â” fast)"
    echo "  2) pts/glmark2        (OpenGL 3D graphics benchmark Ã¢Â€Â” fast)"
    echo "  3) pts/unigine-super  (Unigine Superposition 3D stress test Ã¢Â€Â” heavy)"
    echo "  4) pts/gravitymark    (GravityMark via PTS)"
    echo "  5) Enter a custom PTS test/suite name"
    echo ""
    read -rp "Choose benchmark [1-5, default 1]: " PTS_OPT
    PTS_OPT="${PTS_OPT:-1}"

    case "$PTS_OPT" in
      1) PTS_TEST="pts/vkmark" ;;
      2) PTS_TEST="pts/glmark2" ;;
      3) PTS_TEST="pts/unigine-super" ;;
      4) PTS_TEST="pts/gravitymark" ;;
      5) read -rp "Enter PTS test or suite name (e.g., pts/unigine-heaven): " PTS_TEST ;;
      *) echo "Invalid selection."; sleep 1.5; continue ;;
    esac

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    PTS_CMD="$RETURN_TRAP; echo '=== PHORONIX TEST SUITE: $PTS_TEST (VISIBLE NVIDIA WINDOW) ===' && echo 'Press Ctrl+C to stop and return to menu.' && echo '' && env $GUI_ENV $NVIDIA_RENDER_ENV phoronix-test-suite benchmark $PTS_TEST; $RETURN_END"

    PANE_PTS=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "PHORONIX" "$PTS_CMD")
    setup_right_panes "$PANE_PTS"

    tmux select-pane -t "$PANE_PTS"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  # --- MODE 6: FURMARK ---
  if [ "$MODE" = "6" ]; then
    FM_BIN=$(find "$FURMARK_DIR" "$HOME/FurMark"* -maxdepth 3 -type f -name "furmark" 2>/dev/null | head -n 1 || true)

    if [ -z "$FM_BIN" ]; then
      echo "FurMark not found. Installing 7z and downloading FurMark 2 for Linux x64..."
      command -v 7z >/dev/null 2>&1 || (sudo apt update && sudo apt install -y p7zip-full)
      FM_URL="https://gpumagick.com/downloads/files/2025/fm2/2_10_dbc69dd0a08da5ff09169a4fc759ddaa/FurMark_2.10.2_linux64.7z"
      TMP_FM=$(mktemp -d)
      curl -fL "$FM_URL" -o "$TMP_FM/furmark.7z"
      mkdir -p "$FURMARK_DIR"
      7z x "$TMP_FM/furmark.7z" -o"$FURMARK_DIR" -y >/dev/null
      rm -rf "$TMP_FM"
      FM_BIN=$(find "$FURMARK_DIR" -maxdepth 3 -type f -name "furmark" 2>/dev/null | head -n 1 || true)
    fi

    if [ -z "$FM_BIN" ]; then
      echo "ERROR: Could not locate furmark binary in $FURMARK_DIR."; sleep 2; continue
    fi

    chmod +x "$FM_BIN"
    FM_DIR=$(dirname "$FM_BIN")

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    FM_CMD="$RETURN_TRAP; cd '$FM_DIR' && echo '=== FURMARK 2 GPU STRESS TEST (NVIDIA) ===' && echo 'Close the FurMark window or press Ctrl+C to return to menu.' && echo '' && env $GUI_ENV $NVIDIA_RENDER_ENV ./furmark --demo furmark-vk --width 1920 --height 1080; $RETURN_END"

    PANE_FM=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "FURMARK" "$FM_CMD")
    setup_right_panes "$PANE_FM"

    tmux select-pane -t "$PANE_FM"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  # --- MODE 7: CUDA-MEMTEST ---
  if [ "$MODE" = "7" ]; then
    CMT_PKGS=()
    command -v git   >/dev/null 2>&1 || CMT_PKGS+=("git")
    command -v cmake >/dev/null 2>&1 || CMT_PKGS+=("cmake")
    command -v make  >/dev/null 2>&1 || CMT_PKGS+=("build-essential")
    command -v nvcc  >/dev/null 2>&1 || CMT_PKGS+=("nvidia-cuda-toolkit")

    if [ "${#CMT_PKGS[@]}" -gt 0 ]; then
      echo "cuda-memtest requires: ${CMT_PKGS[*]}"
      read -rp "Install them now via apt? [Y/n]: " INSTALL_CMT
      if [[ ! "$INSTALL_CMT" =~ ^[Nn]$ ]]; then
        sudo apt update && sudo apt install -y "${CMT_PKGS[@]}"
      else
        echo "Cannot build cuda-memtest without: ${CMT_PKGS[*]}"
        sleep 2; continue
      fi
    fi

    CMT_BIN=$(find "$CUDAMEMTEST_DIR" -maxdepth 3 -type f -name "cuda_memtest" 2>/dev/null | head -n 1 || true)
    if [ -z "$CMT_BIN" ] || [ ! -x "$CMT_BIN" ]; then
      echo "Cloning and building cuda-memtest in $CUDAMEMTEST_DIR..."
      [ -d "$CUDAMEMTEST_DIR" ] || git clone https://github.com/ComputationalRadiationPhysics/cuda_memtest.git "$CUDAMEMTEST_DIR"
      mkdir -p "$CUDAMEMTEST_DIR/build"
      (cd "$CUDAMEMTEST_DIR/build" && cmake .. -DCMAKE_CUDA_ARCHITECTURES=86 && make -j"$(nproc)")
      CMT_BIN=$(find "$CUDAMEMTEST_DIR" -maxdepth 3 -type f -name "cuda_memtest" 2>/dev/null | head -n 1 || true)
    fi

    if [ -z "$CMT_BIN" ] || [ ! -x "$CMT_BIN" ]; then
      echo "ERROR: Could not locate cuda_memtest binary after build."; sleep 2; continue
    fi

    echo ""
    read -rp "Enter number of test passes [default: 2, or 0 for continuous]: " CMT_PASSES
    CMT_PASSES="${CMT_PASSES:-2}"
    if ! [[ "$CMT_PASSES" =~ ^[0-9]+$ ]]; then
      echo "Invalid pass count."; sleep 1.5; continue
    fi

    CMT_ARGS="--stress"
    [ "$CMT_PASSES" -gt 0 ] && CMT_ARGS="--num_passes $CMT_PASSES"

    pkill -f "llama-server" 2>/dev/null || true
    tmux kill-session -t "$SESSION" 2>/dev/null || true
    sleep 0.5

    CMT_CMD="$RETURN_TRAP; echo '=== CUDA-MEMTEST VRAM INTEGRITY TEST ===' && echo 'Press Ctrl+C at any time to stop and return to menu.' && echo '' && '$CMT_BIN' $CMT_ARGS; $RETURN_END"

    PANE_CMT=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "CUDA-MEMTEST" "$CMT_CMD")
    setup_right_panes "$PANE_CMT"

    tmux select-pane -t "$PANE_CMT"
    tmux attach-session -t "$SESSION" || true
    continue
  fi

  if [ "$MODE" != "1" ]; then
    echo "Invalid selection."
    sleep 1.5
    continue
  fi

  # ==========================================
  # 3. LLM MODE: SCAN LOCAL + FETCH ONLINE
  # ==========================================
  if [ ! -x "$LLAMA_BIN" ]; then
    echo "ERROR: Could not find executable at $LLAMA_BIN"
    sleep 2; continue
  fi

  read -rp "Enter your GPU VRAM in GB (e.g., 8, 12, 16, 24, 32): " VRAM
  if ! [[ "$VRAM" =~ ^[0-9]+$ ]]; then
    echo "Please enter a valid whole number."; sleep 1.5; continue
  fi

  CTX=16384
  [ "$VRAM" -lt 12 ] && CTX=8192
  [ "$VRAM" -ge 24 ] && CTX=32768

  echo ""
  echo "Scanning local disk and fetching latest + uncensored GGUF models (>=10 downloads) from Hugging Face..."

  mapfile -t LOCAL_ENTRIES < <(python3 - "$VRAM" "$SCRIPT_DIR" << 'LOCALEOF'
import os, sys, datetime, re

vram_gb = float(sys.argv[1])
script_dir = sys.argv[2]
max_model_gb = max(vram_gb - 1.5, vram_gb * 0.9)
home = os.path.expanduser("~")
search_roots = [
    script_dir,
    os.path.join(home, ".cache", "llama.cpp"),
    os.path.join(home, ".cache", "huggingface"),
    os.path.join(home, "models"),
    os.path.join(home, "llama.cpp", "models"),
    os.path.join(home, "Downloads"),
]

seen_paths = set()
found = []

for root_dir in search_roots:
    if not os.path.isdir(root_dir):
        continue
    for dirpath, _, filenames in os.walk(root_dir):
        for fname in filenames:
            if not fname.endswith(".gguf"):
                continue
            low = fname.lower()
            if "mmproj" in low or "ggml-vocab" in low:
                continue
            if re.search(r'-000(0[2-9]|[1-9][0-9])-of-', low):
                continue
            full_path = os.path.join(dirpath, fname)
            real_path = os.path.realpath(full_path)
            if real_path in seen_paths:
                continue
            try:
                st = os.stat(real_path)
            except OSError:
                continue
            if st.st_size < 500_000_000:
                continue
            seen_paths.add(real_path)
            size_gb = st.st_size / (1024**3)
            date_str = datetime.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d")
            fit_note = "" if size_gb <= max_model_gb else " [MAY EXCEED VRAM]"
            disp_path = full_path.replace(home, "~", 1)
            found.append((date_str, full_path, size_gb, f"{fname}{fit_note}  (Path: {disp_path})"))

found.sort(key=lambda x: x[0], reverse=True)
for date_str, full_path, size_gb, label in found:
    print(f"LOCAL|{full_path}|{date_str}|{size_gb:.2f} GB|-|-|{label}")
LOCALEOF
  )

  mapfile -t ONLINE_ENTRIES < <(python3 - "$VRAM" << 'PYEOF'
import sys, json, urllib.request, re
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor

vram_gb = float(sys.argv[1])
max_model_gb = max(vram_gb - 2.0, vram_gb * 0.85)

preferred_quants = ["Q6_K", "Q5_K_M", "UD-Q4_K_XL", "Q4_K_M", "UD-IQ4_XS", "IQ4_XS", "Q4_K_S", "Q8_0"]

def fmt_num(n):
    try:
        n = int(n)
    except (TypeError, ValueError):
        return "-"
    if n >= 1_000_000:
        return f"{n/1_000_000:.1f}M"
    if n >= 1_000:
        return f"{n/1_000:.1f}k"
    return str(n)

def fetch_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "llama-launcher/1.0"})
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.loads(resp.read().decode())

queries = [
    "https://huggingface.co/api/models?author=unsloth&search=GGUF&sort=lastModified&direction=-1&limit=8",
    "https://huggingface.co/api/models?author=bartowski&search=GGUF&sort=lastModified&direction=-1&limit=8",
    "https://huggingface.co/api/models?search=Uncensored+GGUF&sort=downloads&direction=-1&limit=12",
    "https://huggingface.co/api/models?search=Qwen4-35B-A3B-Uncensored&sort=downloads&direction=-1&limit=6",
]

pinned_repos = [
    "AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF",
    "OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v2-GGUF",
    "dealignai/Qwen4-35B-A3B-UNCENSORED-GGUF",
]

repo_map = {}
for url in queries:
    try:
        for r in fetch_json(url):
            rid = r.get("id", "")
            dl = int(r.get("downloads") or 0)
            if rid and dl >= 10:
                repo_map[rid] = (rid, r.get("lastModified", "Unknown")[:10], dl, int(r.get("likes") or 0))
    except Exception:
        continue

for prid in pinned_repos:
    if prid not in repo_map:
        repo_map[prid] = (prid, "Unknown", 0, 0)

def inspect_repo(item):
    repo_id, date_str, dl, likes = item
    try:
        info = fetch_json(f"https://huggingface.co/api/models/{repo_id}?blobs=true")
    except Exception:
        return None

    dl = int(info.get("downloads") or dl or 0)
    likes = int(info.get("likes") or likes or 0)
    if dl < 10:
        return None
    if date_str == "Unknown":
        date_str = (info.get("lastModified") or "Unknown")[:10]

    quant_sizes = defaultdict(float)
    for s in info.get("siblings", []):
        fname = s.get("rfilename", "")
        size_b = s.get("size") or (s.get("lfs") or {}).get("size") or 0
        if not fname.endswith(".gguf") or "mmproj" in fname.lower() or size_b < 100_000_000:
            continue
        m = re.search(r'((?:UD-)?(?:IQ|Q)[0-9]_[A-Z0-9_]+)', fname, re.IGNORECASE)
        quant = m.group(1).upper() if m else fname.replace(".gguf", "")
        quant_sizes[quant] += size_b / (1024**3)

    fitting = [(q, sz) for q, sz in quant_sizes.items() if 0.5 <= sz <= max_model_gb]
    if not fitting:
        return None

    best = None
    for pq in preferred_quants:
        for q, sz in fitting:
            if pq.upper() == q.upper():
                best = (q, sz)
                break
        if best:
            break

    if not best:
        fitting.sort(key=lambda x: x[1], reverse=True)
        best = fitting[0]

    is_uncensored = "uncensored" in repo_id.lower() or "heretic" in repo_id.lower() or "abliterated" in repo_id.lower()
    tag = " [UNCENSORED]" if is_uncensored else ""
    return (is_uncensored, date_str, dl, f"{repo_id}:{best[0]}", best[1], fmt_num(dl), fmt_num(likes), f"{repo_id}:{best[0]}{tag}")

results = []
with ThreadPoolExecutor(max_workers=8) as ex:
    for res in ex.map(inspect_repo, repo_map.values()):
        if res:
            results.append(res)

results.sort(key=lambda x: (x[0], x[1], x[2]), reverse=True)
seen = set()
count = 0
for _, date_str, _, hf_spec, size_gb, dl_str, likes_str, label in results:
    if hf_spec not in seen:
        seen.add(hf_spec)
        print(f"HF|{hf_spec}|{date_str}|{size_gb:.2f} GB|{dl_str}|{likes_str}|{label}")
        count += 1
        if count >= 15:
            break
PYEOF
  )

  if [ "${#ONLINE_ENTRIES[@]}" -eq 0 ]; then
    if [ "$VRAM" -lt 16 ]; then
      ONLINE_ENTRIES=(
        "HF|unsloth/Qwen3.5-9B-GGUF:Q6_K|2026-03-01|7.50 GB|-|-|unsloth/Qwen3.5-9B-GGUF:Q6_K"
        "HF|bartowski/Qwen2.5-Coder-14B-Instruct-GGUF:Q4_K_M|2025-11-12|8.90 GB|-|-|bartowski/Qwen2.5-Coder-14B-Instruct-GGUF:Q4_K_M"
      )
    else
      ONLINE_ENTRIES=(
        "HF|AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF:Q4_K_M|2026-12-06|21.00 GB|-|-|AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF:Q4_K_M [UNCENSORED]"
        "HF|unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS|2026-12-04|20.50 GB|-|-|unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS"
      )
    fi
  fi

  ALL_ENTRIES=("${LOCAL_ENTRIES[@]}" "${ONLINE_ENTRIES[@]}")

  echo ""
  printf "  %-4s %-11s %-11s %-9s %-8s %-7s %s\n" "#" "STATUS" "DATE" "SIZE" "DL(30d)" "LIKES" "MODEL / LOCAL PATH"
  printf "  %-4s %-11s %-11s %-9s %-8s %-7s %s\n" "---" "----------" "----------" "--------" "-------" "------" "--------------------------------------------------"

  MODEL_TYPES=()
  MODEL_TARGETS=()
  for i in "${!ALL_ENTRIES[@]}"; do
    IFS='|' read -r m_type m_target m_date m_size m_dl m_likes m_label <<< "${ALL_ENTRIES[$i]}"
    MODEL_TYPES+=("$m_type")
    MODEL_TARGETS+=("$m_target")
    if [ "$m_type" = "LOCAL" ]; then
      status_tag="[LOCAL]"
    else
      status_tag="[DOWNLOAD]"
    fi
    printf "  %-4s %-11s %-11s %-9s %-8s %-7s %s\n" "$((i + 1)))" "$status_tag" "$m_date" "$m_size" "$m_dl" "$m_likes" "$m_label"
  done

  echo ""
  read -rp "Select a model number [1-${#ALL_ENTRIES[@]}]: " CHOICE
  if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || [ "$CHOICE" -lt 1 ] || [ "$CHOICE" -gt "${#ALL_ENTRIES[@]}" ]; then
    echo "Invalid selection."; sleep 1.5; continue
  fi

  IDX=$((CHOICE - 1))
  SELECTED_TYPE="${MODEL_TYPES[$IDX]}"
  SELECTED_TARGET="${MODEL_TARGETS[$IDX]}"

  if [ "$SELECTED_TYPE" = "LOCAL" ]; then
    MODEL_ARG="-m \"$SELECTED_TARGET\""
    echo "Launching local model: $SELECTED_TARGET"
  else
    MODEL_ARG="-hf $SELECTED_TARGET"
    echo "Downloading / launching from Hugging Face: $SELECTED_TARGET"
  fi

  echo ""
  read -rp "Enable Agent Mode (local files, shell, and visible browser)? [Y/n]: " ENABLE_AGENT
  AGENT_FLAGS=""

  if [[ ! "$ENABLE_AGENT" =~ ^[Nn]$ ]]; then
    AGENT_FLAGS="--jinja --agent"
    if command -v npx >/dev/null 2>&1; then
      cat << 'MCPEOF' > "$MCP_CONFIG"
{
  "mcpServers": {
    "playwright": {
      "command": "npx",
      "args": ["-y", "@playwright/mcp@latest"]
    }
  }
}
MCPEOF
      AGENT_FLAGS="$AGENT_FLAGS --mcp-servers-config $MCP_CONFIG"
      echo "Agent Mode enabled: Local files + Shell + Visible Browser (Playwright MCP)."
    else
      echo "Agent Mode enabled: Local files + Shell (install nodejs/npm for Playwright browser control)."
    fi
  fi

  pkill -f "llama-server" 2>/dev/null || true
  tmux kill-session -t "$SESSION" 2>/dev/null || true
  sleep 0.5

  MODEL_CMD="$RETURN_TRAP; $LLAMA_BIN $MODEL_ARG --host 127.0.0.1 --port 8080 -ngl 99 -c $CTX -np 1 -fa on --cache-type-k q8_0 --cache-type-v q8_0 $AGENT_FLAGS; $RETURN_END"
  STRESS_CMD="trap 'echo \"\"; echo \"Stopping LLM stress test and returning to menu...\"; pkill -f llama-server 2>/dev/null || true; tmux kill-session -t \"$SESSION\" 2>/dev/null' INT; echo 'Press Ctrl+C to stop LLM stress test and return to menu.'; while true; do echo \"--- \$(date +%T) Starting stress run ---\"; curl -s http://127.0.0.1:8080/v1/chat/completions -H \"Content-Type: application/json\" -d '{\"messages\":[{\"role\":\"user\",\"content\":\"Write an exhaustive, highly technical 2000-word textbook chapter covering Linux kernel memory management, GPU CUDA architecture, and distributed networking protocols with code examples.\"}],\"max_tokens\":2048,\"temperature\":0.9}' | grep -o '\"predicted_per_second\":[0-9.]*'; sleep 1; done"

  PANE_SERVER=$(tmux new-session -d -P -F "#{pane_id}" -s "$SESSION" -n "LLM" "$MODEL_CMD")
  setup_right_panes "$PANE_SERVER"
  PANE_STRESS=$(tmux split-window -v -P -F "#{pane_id}" -t "$PANE_SERVER")

  sleep 0.5
  tmux send-keys -t "$PANE_STRESS" "$STRESS_CMD" C-m

  tmux select-pane -t "$PANE_STRESS"
  tmux attach-session -t "$SESSION" || true
  pkill -f "llama-server" 2>/dev/null || true
done
