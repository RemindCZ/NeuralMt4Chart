@echo off
start "" "%~dp0bin\NeuralMT4chart.exe" "--data=%~dp0data\BTCUSD_M1_demo.csv" "--model=%~dp0data\BTCUSD_M1_LSTM.rnn" --live --prediction-window
