#!/usr/bin/env python3
"""
Background text-job loop benchmark/test on the Apple Neural Engine (Core AI).

Loads Gemma 4 E2B once onto the ANE, then processes a queue of independent
text jobs in a background loop (resetting conversation per job so KV cache
stays bounded) while reporting per-job latency, throughput, CPU %, and RSS.
"""

import argparse
import os
import queue
import signal
import sys
import threading
import time
import psutil
import litert_lm

SAMPLE_JOBS = [
    "Classify this support ticket as billing, bug, or feature (one word): 'My invoice charged twice this month.'",
    "Extract JSON with keys {action, due} from: 'Remind me to renew my passport next Friday.'",
    "Summarize in <= 12 words: 'Apple Silicon unified memory lets CPU, GPU, and Neural Engine share tensors.'",
    "Rewrite more concisely: 'Due to the fact that the server was down, we could not finish the deploy.'",
    "Generate 3 comma-separated tags for: 'Sourdough focaccia with rosemary, sea salt, and olive oil.'",
]

stop_event = threading.Event()


def handle_signal(signum, _frame):
    print(f"\n[bg-loop] Received signal {signum}, stopping after current job...", flush=True)
    stop_event.set()


def main():
    parser = argparse.ArgumentParser(description="Test a background text-job loop on the ANE.")
    parser.add_argument(
        "--model",
        default=os.path.expanduser("~/models/gemma-4-E2B-it_coreai_4k.litertlm"),
        help="Path to .litertlm model",
    )
    parser.add_argument(
        "--iterations",
        type=int,
        default=5,
        help="Number of jobs to run (0 = run forever until Ctrl+C)",
    )
    parser.add_argument(
        "--interval",
        type=float,
        default=0.5,
        help="Seconds to sleep between background jobs",
    )
    args = parser.parse_args()

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    proc = psutil.Process(os.getpid())
    proc.cpu_percent(interval=None)  # prime CPU counter

    print(f"[bg-loop] Loading {args.model} onto ANE (text-only)...", flush=True)
    t_load0 = time.perf_counter()

    # Text-only background loop: no vision_backend or audio_backend needed!
    with litert_lm.Engine(
        args.model,
        backend=litert_lm.Backend.NPU(),
    ) as engine:
        load_s = time.perf_counter() - t_load0
        rss_mb = proc.memory_info().rss / (1024 * 1024)
        print(f"[bg-loop] Ready on ANE in {load_s:.2f}s (RSS: {rss_mb:.0f} MB)\n", flush=True)

        job_queue: queue.Queue[tuple[int, str]] = queue.Queue()
        total_jobs = args.iterations if args.iterations > 0 else None

        # Producer thread simulating incoming background jobs
        def producer():
            idx = 0
            while not stop_event.is_set():
                if total_jobs is not None and idx >= total_jobs:
                    break
                prompt = SAMPLE_JOBS[idx % len(SAMPLE_JOBS)]
                job_queue.put((idx + 1, prompt))
                idx += 1
                if args.interval > 0 and (total_jobs is None or idx < total_jobs):
                    stop_event.wait(args.interval)
            job_queue.put((-1, ""))  # sentinel

        prod_thread = threading.Thread(target=producer, daemon=True)
        prod_thread.start()

        latencies = []
        while not stop_event.is_set():
            job_id, prompt = job_queue.get()
            if job_id == -1:
                break

            proc.cpu_percent(interval=None)
            t0 = time.perf_counter()
            with engine.create_conversation() as conv:
                reply = conv.send_message(prompt)
            dt = time.perf_counter() - t0
            cpu_pct = proc.cpu_percent(interval=None)
            rss_mb = proc.memory_info().rss / (1024 * 1024)
            latencies.append(dt)

            text = str(reply).strip().replace("\n", " ")
            if len(text) > 120:
                text = text[:117] + "..."
            print(
                f"[job #{job_id:02d}] {dt:.3f}s | CPU {cpu_pct:5.1f}% | RSS {rss_mb:6.0f} MB | {text}",
                flush=True,
            )

        if latencies:
            avg_s = sum(latencies) / len(latencies)
            print(
                f"\n[bg-loop] Completed {len(latencies)} jobs | "
                f"avg: {avg_s:.3f}s | min: {min(latencies):.3f}s | max: {max(latencies):.3f}s",
                flush=True,
            )


if __name__ == "__main__":
    main()
