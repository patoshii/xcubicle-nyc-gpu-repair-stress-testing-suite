# XCUBICLE GPU Stress Testing Suite (v1.0)

Built by **XCUBICLE** (https://g.page/xcubicle), an NYC-based GPU repair shop, this all-in-one stress testing suite is designed to validate graphics cards after hardware repairs. It pushes GPUs across core power draw, VRAM integrity, ray tracing, and LLM inference stability—all orchestrated from a single script.

## Overview

When a card comes off the repair bench, it needs more than a quick boot test. This suite launches a multi-pane **tmux** workspace that runs back-to-back diagnostics while streaming live core and memory telemetry. If a crash or hardware fault occurs, the error is automatically logged to a dedicated file and surfaced on-screen. You can also plug in your own LLM API key to automatically analyze and interpret crash logs.

## Features

* **Single-Script Deployment:** Everything runs from one standalone `.sh` file.
* **Automatic Dependency Management:** Detects and downloads all required packages and testing tools on first run.
* **Live Telemetry & Crash Logging:** Runs inside a `tmux` session with real-time core/memory stats, dedicated per-crash log files, and on-screen fault alerts.
* **AI-Assisted Error Analysis:** Optional LLM API integration to interpret crash logs and speed up diagnostics.
* **Comprehensive Test Bench:**
  * **LLM Stability Test:** Pulls models directly from Hugging Face, automatically filtered to match your GPU's available VRAM.
  * **FurMark:** Heavy core load and thermal/power-draw validation.
  * **GravityMark (Ray Tracing):** Dedicated ray tracing stability and rendering test.
  * **Memtest & GPU Burn:** Deep VRAM error checking and sustained compute load.

## Installation & Usage

1. sudo apt install tmux
2. chmod +x run_xcubicle_gpu_testing.sh
3. ./run_xcubicle_gpu_testing.sh

![App Screenshot](1.jpg)
![App Screenshot](2.jpg)

---

Copyright 2026 XCUBICLE

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the “Software”), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
