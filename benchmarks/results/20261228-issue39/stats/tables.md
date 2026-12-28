# Issue #39 — tabelle statistiche (generate da issue39-stats.py)

Soglia di rilevanza pratica dichiarata: **±3%** (PLAN.md, pre-esecuzione). Mediane su repliche appaiate; CI95 = mean ± 1.96·SEM; nessuna misura scartata.

## Unità — mediana `output_tok_s` per profilo

| Suite/subset | C | Fase | A mediana [n] | B mediana [n] | C mediana [n] | B−A % [pairs] | C−B % [pairs] | C−A % [pairs] |
|---|---|---|---|---|---|---|---|---|
| longctx/131072 | 1 | probe-1 | 3.133 [10] | 3.133 [10] | 3.136 [10] | -0.1% [10] entro la rilevanza pratica | +0.0% [10] inconcludente (CI attraversa la soglia) | +0.0% [10] inconcludente (CI attraversa la soglia) |
| longctx/131072 | 1 | probe-2 | 64.993 [10] | 65.057 [10] | 65.213 [10] | +0.3% [10] entro la rilevanza pratica | +0.1% [10] inconcludente (CI attraversa la soglia) | +0.3% [10] inconcludente (CI attraversa la soglia) |
| longctx/255000 | 1 | probe-1 | 1.255 [10] | 1.255 [10] | 1.256 [10] | -0.1% [10] entro la rilevanza pratica | +0.0% [10] entro la rilevanza pratica | +0.0% [10] entro la rilevanza pratica |
| longctx/255000 | 1 | probe-2 | 26.391 [10] | 26.489 [10] | 26.377 [10] | +0.4% [10] entro la rilevanza pratica | -0.3% [10] entro la rilevanza pratica | -0.0% [10] inconcludente (CI attraversa la soglia) |
| longctx/32768 | 1 | probe-1 | 12.088 [10] | 12.101 [10] | 12.109 [10] | +0.0% [10] entro la rilevanza pratica | +0.1% [10] entro la rilevanza pratica | +0.2% [10] entro la rilevanza pratica |
| longctx/32768 | 1 | probe-2 | 51.779 [10] | 51.906 [10] | 51.856 [10] | +0.4% [10] entro la rilevanza pratica | -0.2% [10] entro la rilevanza pratica | +0.1% [10] entro la rilevanza pratica |
| speedbench/summarization | 1 | measure | 140.195 [10] | 139.992 [10] | 140.257 [10] | -0.0% [10] inconcludente (CI attraversa la soglia) | +0.2% [10] inconcludente (CI attraversa la soglia) | -0.0% [10] inconcludente (CI attraversa la soglia) |
| speedbench/summarization | 4 | measure | 253.691 [10] | 274.433 [10] | 274.927 [10] | +9.3% [10] guadagno | +0.1% [10] entro la rilevanza pratica | +9.1% [10] guadagno |
| speedbench/summarization | 8 | measure | 363.933 [10] | 366.147 [10] | 366.218 [10] | +0.4% [10] inconcludente (CI attraversa la soglia) | +0.2% [10] inconcludente (CI attraversa la soglia) | +0.6% [10] inconcludente (CI attraversa la soglia) |
| speedbench/writing | 1 | measure | 120.302 [10] | 119.913 [10] | 123.331 [10] | -0.5% [10] inconcludente (CI attraversa la soglia) | +0.2% [10] inconcludente (CI attraversa la soglia) | -0.1% [10] inconcludente (CI attraversa la soglia) |
| speedbench/writing | 4 | measure | 238.847 [10] | 239.922 [10] | 239.959 [10] | -0.2% [10] inconcludente (CI attraversa la soglia) | -0.1% [10] inconcludente (CI attraversa la soglia) | +0.7% [10] inconcludente (CI attraversa la soglia) |
| speedbench/writing | 8 | measure | 310.923 [10] | 309.099 [10] | 310.524 [10] | -0.3% [10] inconcludente (CI attraversa la soglia) | +0.4% [10] inconcludente (CI attraversa la soglia) | -0.3% [10] entro la rilevanza pratica |
| throughput | 1 | measure | 109.305 [10] | 109.427 [10] | 109.476 [10] | +0.2% [10] inconcludente (CI attraversa la soglia) | +0.1% [10] inconcludente (CI attraversa la soglia) | +0.3% [10] inconcludente (CI attraversa la soglia) |
| throughput | 4 | measure | 187.195 [10] | 186.401 [10] | 186.427 [10] | -0.7% [10] inconcludente (CI attraversa la soglia) | +0.5% [10] inconcludente (CI attraversa la soglia) | -0.3% [10] inconcludente (CI attraversa la soglia) |
| throughput | 8 | measure | 242.716 [10] | 233.921 [10] | 242.522 [10] | -4.0% [10] inconcludente (CI attraversa la soglia) | +3.5% [10] inconcludente (CI attraversa la soglia) | +0.5% [10] inconcludente (CI attraversa la soglia) |

