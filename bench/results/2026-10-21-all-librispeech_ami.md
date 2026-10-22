# ASR benchmark 2026-10-21

- Command: `scripts/bench.sh --models all --sets librispeech,ami`
- Machine: Apple M5 Pro, 64 GB, macOS 26.6.1
- Otis revision: 23d2e8923aa2
- Runner: bench/runner (mlx-audio-swift 0.1.3, otis Package.resolved), loads as MLXTranscriber.warmUp, bf16 compute, default generate params
- Pads (leading silence s): parakeet-tdt-0.6b-v3-bf16=0.0 whisper-base.en=0.0 cohere-transcribe-8bit=0.0 whisper-small.en=0.0 whisper-large-v3-turbo=0.0 cohere-transcribe-4bit=0.0 bark-fp16=0.25 bark-4bit=0.25 clean-fp16=0.0 clean-4bit=0.0
- Baseline for Δ: parakeet-tdt-0.6b-v3-bf16

WER % (corpus, Whisper EnglishTextNormalizer, jiwer); 95% CI = 10000 bootstrap resamples over clips; Δ = model − parakeet-tdt-0.6b-v3-bf16, paired bootstrap.

| model | set | n | WER | 95% CI | Δ vs base | Δ 95% CI |
|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-bf16 | librispeech | 100 | 2.21 | 1.44–3.11 | — | — |
| whisper-base.en | librispeech | 100 | 4.66 | 3.34–6.11 | +2.45 * | +1.33–+3.69 |
| cohere-transcribe-8bit | librispeech | 100 | 1.42 | 0.75–2.22 | -0.79 | -1.72–+0.15 |
| whisper-small.en | librispeech | 100 | 3.04 | 1.97–4.21 | +0.83 | -0.16–+1.93 |
| whisper-large-v3-turbo | librispeech | 100 | 3.14 | 1.66–5.09 | +0.93 | -0.39–+2.96 |
| cohere-transcribe-4bit | librispeech | 100 | 1.37 | 0.71–2.17 | -0.83 | -1.78–+0.11 |
| bark-fp16 | librispeech | 100 | 2.70 | 1.78–3.66 | +0.49 | -0.26–+1.32 |
| bark-4bit | librispeech | 100 | 3.24 | 2.28–4.27 | +1.03 * | +0.31–+1.84 |
| clean-fp16 | librispeech | 100 | 2.40 | 1.57–3.30 | +0.20 | -0.46–+0.93 |
| clean-4bit | librispeech | 100 | 2.75 | 1.79–3.79 | +0.54 | -0.24–+1.43 |
| parakeet-tdt-0.6b-v3-bf16 | ami | 50 | 7.13 | 4.83–9.95 | — | — |
| whisper-base.en | ami | 50 | 15.98 | 11.95–20.50 | +8.85 * | +5.58–+12.33 |
| cohere-transcribe-8bit | ami | 50 | 7.13 | 4.64–10.20 | +0.00 | -2.12–+2.06 |
| whisper-small.en | ami | 50 | 14.02 | 10.46–18.07 | +6.90 * | +4.28–+9.84 |
| whisper-large-v3-turbo | ami | 50 | 14.25 | 10.55–18.33 | +7.13 * | +4.23–+10.17 |
| cohere-transcribe-4bit | ami | 50 | 6.90 | 4.57–9.76 | -0.23 | -2.47–+1.80 |
| bark-fp16 | ami | 50 | 6.67 | 4.25–9.56 | -0.46 | -2.33–+1.11 |
| bark-4bit | ami | 50 | 8.28 | 5.37–11.78 | +1.15 | -1.04–+3.39 |
| clean-fp16 | ami | 50 | 13.45 | 9.83–17.62 | +6.32 * | +3.34–+9.49 |
| clean-4bit | ami | 50 | 11.72 | 8.42–15.69 | +4.60 * | +1.88–+7.38 |

`*` = 95% CI of the paired delta excludes 0.

| model | set | load s | prime s | lat p50 ms | lat p90 ms | lat max ms | RTFx | load MLX peak GB | max clip MLX peak GB | max RSS GB | max footprint GB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-bf16 | librispeech | 0.19 | 0.04 | 36 | 71 | 144 | 178 | 1.32 | 2.04 | 1.47 | 9.73 |
| parakeet-tdt-0.6b-v3-bf16 | ami | 0.19 | 0.04 | 39 | 54 | 112 | 165 | 1.32 | 1.84 | 1.50 | 10.87 |
| whisper-base.en | librispeech | 0.13 | 0.03 | 71 | 130 | 237 | 98 | 0.67 | 0.72 | 0.27 | 0.92 |
| whisper-base.en | ami | 0.13 | 0.03 | 60 | 98 | 221 | 105 | 0.67 | 0.72 | 0.27 | 0.92 |
| cohere-transcribe-8bit | librispeech | 0.37 | 0.08 | 110 | 217 | 426 | 59 | 2.68 | 3.30 | 2.52 | 3.80 |
| cohere-transcribe-8bit | ami | 0.37 | 0.08 | 113 | 151 | 366 | 56 | 2.68 | 3.10 | 2.52 | 3.80 |
| whisper-small.en | librispeech | 0.16 | 0.06 | 163 | 341 | 710 | 39 | 1.62 | 1.64 | 0.63 | 2.15 |
| whisper-small.en | ami | 0.16 | 0.06 | 131 | 216 | 488 | 46 | 1.62 | 1.64 | 0.63 | 2.15 |
| whisper-large-v3-turbo | librispeech | 0.26 | 0.18 | 313 | 477 | 843 | 23 | 3.09 | 3.09 | 1.77 | 3.76 |
| whisper-large-v3-turbo | ami | 0.26 | 0.18 | 288 | 363 | 672 | 23 | 3.09 | 3.09 | 1.78 | 3.77 |
| cohere-transcribe-4bit | librispeech | 0.27 | 0.08 | 101 | 188 | 389 | 66 | 1.72 | 2.39 | 1.61 | 2.86 |
| cohere-transcribe-4bit | ami | 0.27 | 0.08 | 101 | 132 | 313 | 64 | 1.72 | 2.19 | 1.61 | 2.86 |
| bark-fp16 | librispeech | 0.24 | 0.03 | 38 | 78 | 158 | 168 | 2.55 | 2.05 | 1.48 | 11.11 |
| bark-fp16 | ami | 0.24 | 0.03 | 40 | 56 | 121 | 160 | 2.55 | 1.86 | 1.50 | 12.19 |
| bark-4bit | librispeech | 0.17 | 0.03 | 32 | 59 | 120 | 205 | 0.71 | 1.10 | 0.70 | 6.12 |
| bark-4bit | ami | 0.17 | 0.03 | 34 | 45 | 93 | 191 | 0.71 | 0.93 | 0.73 | 6.95 |
| clean-fp16 | librispeech | 0.22 | 0.03 | 38 | 76 | 169 | 169 | 2.55 | 2.04 | 1.47 | 10.68 |
| clean-fp16 | ami | 0.22 | 0.03 | 40 | 53 | 115 | 162 | 2.55 | 1.84 | 1.50 | 11.83 |
| clean-4bit | librispeech | 0.18 | 0.04 | 32 | 59 | 124 | 206 | 0.71 | 1.09 | 0.69 | 5.90 |
| clean-4bit | ami | 0.18 | 0.04 | 33 | 44 | 92 | 194 | 0.71 | 0.92 | 0.72 | 6.72 |

![WER vs size](2026-10-21-all-librispeech_ami.png)
