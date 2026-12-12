# Ověření RFNN 2.0.0

Datum: 12. 12. 2026. Prostředí: Windows x64, MetaTrader 5 / MetaEditor 5, NVIDIA GeForce RTX 3060 12 GB, CUDA 13, REMIND.CZ DLL 2.3.0 (`DN_GetVersion() = 20300`).

- `RFNN_Remind.mq5`: 0 chyb, 0 varování.
- `tests/RFNN_Smoke.mq5`: 0 chyb, 0 varování.
- Nativní běh v MT5: **108 kontrol, 0 selhání**; celý výstup v [native-mt5-report.txt](native-mt5-report.txt).
- BPN, LSTM, GRU i Elman RNN absolvovaly skutečné GPU učení. Test kontroluje pokles chyby na učitelném syntetickém vzorku, predikci během práce odděleného učebního modelu a shodu obnovených vah.
- Nový tick změnil aktuální cenu predikce při pozastaveném učení. Předpověď zachycená na uzavřené svíčce zůstala zachovaná.
- Na cenovém grafu byly ověřeny zlatá projekce, cílový bod a vstupní rámeček. Po připojení běžného indikátoru dokončil časovač historii i bez dalších ticků. Opakované načtení šablony ponechalo jediný cílový bod a ovládací panel.
- Samostatně byla v grafu vyzkoušena tlačítka RUN TRAINING a PAUSE TRAINING: běh pokračoval ve stovkách epoch a po pozastavení zůstala cenová projekce zobrazená.

DLL SHA-256: `839a8715bdd50bf9814c5b61043a92e2351d805120da2214f65dee655657e5c0`.

![Nativní graf RFNN v MT5](RFNN-preview.png)

Snímek zachycuje syntetický testovací trh a běžný indikátor přímo v MT5. Tenká zlatá historie je přepočet modelem, který mohl dané vzorky vidět při učení. Tento test ověřuje výpočet, integraci a živou vizualizaci; není testem ziskovosti ani důkazem predikce reálného trhu.
