# LiteRT ANE

A self-contained native macOS SwiftUI app for setting up and running [Google AI Edge LiteRT-LM](https://developers.google.com/edge/litert/next/litert_lm_npu#apple) models on the **Apple Neural Engine (ANE)** via Apple's Core AI framework.

No Homebrew, Xcode Command Line Tools, or system Python required at runtime—the app bundles a standalone `uv` binary, installs an isolated relocatable Python 3.13 runtime, installs `litert-lm-nightly` and `ai-edge-litert-sdk-apple-coreai-nightly`, verifies the Core AI dispatch library, and downloads ANE-compiled Gemma models directly inside the app.

## Requirements

- Apple Silicon Mac (`arm64`)
- macOS 27 or later

## Features

- **One-click self-contained setup:** Automatically provisions standalone Python 3.13 (`~/litert-lm-ane/python`), isolated virtual environment (`~/litert-lm-ane/venv`), `litert-lm-nightly`, and `ai-edge-litert-sdk-apple-coreai-nightly`, then verifies `ai_edge_litert_sdk_apple_coreai.get_dispatch_lib_dir()`.
- **Built-in model manager:** Native `URLSession` downloads with progress, speed, and cancellation (stored in `~/models/`):
  - **Gemma 4 E2B (4K)** — `3.19 GB` (text, image, audio; text decoder & drafter on ANE)
  - **Gemma 4 E2B (4K–32K)** — `3.20 GB` (up to 32K context across 5 buckets)
  - **EmbeddingGemma 2 (740M)** — `0.49 GB` (768-dim multimodal embeddings, whole model on ANE)
- **Warm ANE Playground:** Keeps a persistent `litert_lm.Engine` + `Conversation` loaded in memory (`PersistentANEWorker.swift`) so the model compiles/loads once (~25s on M4) and subsequent multi-turn replies stream token-by-token in under half a second, with image and audio attachment support.
- **Embeddings Server:** One-click start/stop for `litert-lm serve` on `http://127.0.0.1:9379/v1/embeddings` backed by the ANE, plus an interactive cosine similarity tester.

## Build & Run

### Option 1: Xcode
Open `LiteRTANE.xcodeproj` in Xcode and press **⌘R** (or **Product → Archive** to install).

### Option 2: CLI (`.app` bundle)
```bash
./build_app.sh
open LiteRTANE.app
```

To install it locally:
```bash
cp -R LiteRTANE.app /Applications/
```
