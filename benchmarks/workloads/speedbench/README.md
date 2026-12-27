# Subset congelati SPEED-Bench (writing, summarization)

Subset used by the `speedbench` suite of `benchmarks/runner/jetson_bench.py`
(Jetson AI Lab protocol, Epic #26 / issue #27).

## Provenienza e revisioni (congelate 2026-12-27)

- Dataset: `nvidia/SPEED-Bench`, revisione
  `9a5e0b3efca111030a2c0fbaa05180d33f06d0d4`, config `qualitative`, split
  `test`, file `qualitative/test-00000-of-00001.parquet` (880 righe, 80 per
  categoria; 11 categorie).
- Risoluzione placeholder: le 80 righe `summarization` contengono il marker
  `FULL BENCHMARK DATA SHOULD BE FETCHED FROM THE SOURCE USING SPECDEC_BENCH`
  con il buco `{article}`; il testo è risolto da `abisee/cnn_dailymail`,
  revisione `96df5e686bee6baa90b8bee7c28b81fa3fa6223d`, config `1.0.0`,
  split `test` (tutti gli 80 `src_id` presenti in quello split — verificato
  da `freeze_speedbench.py`, che fallisce altrimenti).
- Rigenerazione: `python3 benchmarks/runner/freeze_speedbench.py
  --qualitative-parquet <parquet> --cnn-test-parquet <parquet> --outdir
  benchmarks/workloads/speedbench` (richiede pyarrow; su Odino
  `pip3 install --user --break-system-packages pyarrow==17.0.0`).

## Regole di congelamento (decisioni documentate)

- **Ordine preservato verbatim**: 80 prompt per categoria nell'ordine del
  parquet qualitativo (nessun ricampionamento, nessun seed di selezione).
- **Solo turn 0** come prompt della richiesta (semantica single-turn,
  allineata a come `vllm bench serve` consuma i dataset); `n_turns` e
  `multiturn` restano visibili nel record (4 righe writing sono multi-turno
  di Spec-Bench: viene usato solo il primo turno).
- Il marker placeholder è rimosso e `{article}` sostituito col testo
  cnn_dailymail; nient'altro è editato.

## Licenza

Dataset governato da `nvidia-evaluation-dataset-license` (NVIDIA Evaluation
Dataset License Agreement). I prompt provengono da sorgenti per lo più
redistribuibili:
WritingBench (Apache-2.0, 66/80 writing), EQ-Bench creative-writing,
Spec-Bench (Apache-2.0, 4 righe writing multi-turno), CNN/DailyMail per
summarization. I file qui pubblicati sono i **testi dei prompt** estratti
dalla qualitative split; il dataset completo (~95 MB, 8944 righe) non è
redistribuito qui. `FREEZE-MANIFEST.json` registra revisioni, sha256 dei
parquet sorgente e dei file congelati.

## Schema dei file `.jsonl`

Una riga per campione:

```json
{"question_id": "...", "category": "writing|summarization",
 "sub_category": "...|null", "src_id": "...", "source": "...",
 "difficulty": "...|null", "multiturn": false, "n_turns": 1,
 "prompt": "testo finale della richiesta"}
```

Checksum sha256 correnti (2026-12-27): vedere `FREEZE-MANIFEST.json` e
`benchmarks/protocol/manifest.json`.