# Модели и тесты без радио

Для запуска с оборудованием см. [инструкцию по подключению SDR](README.md).
Для базовых примеров нужны MATLAB R2024b под Windows x64, Communications Toolbox
и Signal Processing Toolbox с зависимостями. Для LDPC и тестов нужен 5G Toolbox.
Выполните `setup` из корня проекта и выберите пример.

## OFDM (SISO)

```matlab
setup
report = sdr.checkEnvironment();
cfg = sdr.ofdm.config();
siso = sdr.runExperiment(@ofdmBench,cfg);
disp(siso.output.metrics)
sdr.ofdm.plotDiagnostics(siso.output,cfg);
```

С исходными настройками `Frames = 5`, `BER = 0`. Чтобы увидеть влияние шума,
задайте `cfg.Simulation.SNRdB = 15;` и повторите последние три строки.

## MIMO 2×2 с обратной связью

```matlab
cfg = sdr.ofdm.mimoConfig();
mimo = sdr.runExperiment(@ofdmMIMOBench,cfg,SaveResults=true);
disp(mimo.output.metrics)
disp(mimo.output.history)
disp(mimo.artifactPath)
```

Ожидайте `PayloadsDelivered = 5` из 6 пакетов и `FeedbackAccepted = 6` ответов.
`SaveResults=true` пишет конфигурацию, исходники и результат в `results/`.

## RSMA FDMA с двумя абонентами

**ContinuousUE, DATA 256, формат v10.** Включены защита двух индивидуальных
потоков и перераспределение долей общего потока между абонентами.

```matlab
c = sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
    GroupedData=true,IndependentBS=true,ContinuousUE=true, ...
    ProtectPrivate=true,BalanceCommon=true,DurationSeconds=3,ComputeThreads=1);
q = sdr.ofdm.rsmaLiveModel(c,10);
disp(q.metrics)
```

За 10 циклов IQ-модели ожидайте `CSI = [4 4]` и `Status = [9 9]`.
`UserBits` показывает доставленные биты по абонентам.
Для отдельной проверки базовой станции без MEX выполните
`bs = ofdmRSMAIndependentBSBench(c); disp(bs.metrics)`.

## Другие модели

| Задача | Команда MATLAB |
| --- | --- |
| Адаптация модуляции | `a = ofdmAdaptiveBench(sdr.ofdm.adaptiveConfig());` |
| MU-MIMO, взаимный канал TDD | `t = ofdmMUTDDBench(sdr.ofdm.muConfig());` |
| MU-MIMO, отчёты о канале в FDD | `f = ofdmMUFDDBench(sdr.ofdm.muFDDConfig());` |
| Быстрый цикл FDD | `u = ofdmMUFastBench(sdr.ofdm.muFastConfig());` |
| Один кадр RSMA без LDPC | `r = ofdmRSMAOFDMBench(sdr.ofdm.rsmaOFDMConfig());` |

В `t.metrics` и `f.metrics` ожидайте `PayloadsDelivered = [3 3]`, в `r.metrics` —
`Valid = [1 1]`.

## Окна без радио

Кнопка **Старт** запускает модель. **Стоп** или **Stop** завершает сеанс.
Пауза фиксирует просмотр.

| Режим | Команда MATLAB |
| --- | --- |
| OFDM | `app = ofdmLive(Source="simulation",Adaptive=false);` |
| MU-MIMO | `app = ofdmMUFastLive();` |
| RSMA FDMA | `app = ofdmRSMAFDMALive(ContinuousUE=true);` Оставьте «IQ-модель» |

В окне RSMA режим IQ использует 32 символа DATA. Для 256 используйте код выше.

## Потоковые модели с MEX

Если модули из комплекта стенда уже установлены, переходите к выбору модели.
Для самостоятельной сборки нужны C++17 и Communications Toolbox Support
Package for Analog Devices ADALM-PLUTO Radio с libiio. Выберите компилятор
через `mex -setup C++` и выполните

```matlab
cc = "";
sdr.buildNativeTransport(CompilerPath=cc);
sdr.buildNativeTransport(Component="nativeUSBTrace",CompilerPath=cc);
```

Для MinGW с `MW_MINGW64_LOC` замените первую строку на
`cc = fullfile(getenv('MW_MINGW64_LOC'),'bin','g++.exe');`.

- **MIMO 2×2** в модели — `app = ofdmMIMOLive(sdr.ofdm.mimoRealtimeConfig(),RememberSettings=false);`
- **RSMA MockIQ** — возьмите `c` из примера DATA 256. Подготовка десяти
  процессов MATLAB может занять несколько минут, сам обмен длится 3 с.

```matlab
c.Fast.UseNativeMock = true;
c.Fast.MockIQ = true;
out = ofdmMUFastBench(c);
assert(strlength(out.Error)==0,out.Error)
disp(out.metrics.RSMA)
```

## Самопроверка без SDR

```matlab
setup
results = runtests('tests');
assertSuccess(results)
```
