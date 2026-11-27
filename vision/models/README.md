# Modelli OCR: PP-OCRv6 tiny (PaddleOCR) in formato ONNX

| File | Cosa fa | SHA-256 |
| --- | --- | --- |
| `det.onnx` | trova le righe di testo nella foto | `193bab7a04fca699a6c82e6abb5b81bdb28177f0abd4062552b04908dafb19f8` |
| `rec.onnx` | legge ogni riga (latino, italiano compreso, accenti ed €) | `9ef676d6ed3c88256a2d92c640c44f25b0c40947e111b14b8be8f594091563e6` |
| `dict.txt` | i caratteri che `rec.onnx` conosce | `2af150bab777d86fa1ce821f6a37eabea90f1bb99ab9c41f031262e892a747bc` |

- **Modello originale:** PP-OCRv6 tiny di [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR), licenza Apache-2.0.
- **Conversione in ONNX:** presa dal pacchetto PyPI `onnxocr` 4.0.0 ([OnnxOCR](https://github.com/jingsongliujing/OnnxOCR), licenza Apache-2.0),
  cartella `onnxocr/models/ppocrv6/tiny/`.
- I file ONNX contengono solo operatori standard: ONNX Runtime li esegue senza estensioni.

Per cambiare modello (per esempio PP-OCRv6 small, più preciso ma ~4 volte più lento e più pesante in memoria) basta
mettere qui `det.onnx` e `rec.onnx` nuovi (e `dict.txt` se il modello non ha l'elenco dei caratteri al suo interno),
oppure indicare un'altra cartella con `OCR_MODELS`.
