# OFDM, MIMO и RSMA в MATLAB

Модели радиолинии от передачи битов до оценки ошибок на приёмнике.
Для первых примеров достаточно MATLAB с пакетами ниже.

## Первый запуск

Проверено в **MATLAB R2024b под Windows x64**. Установите Communications Toolbox
и Signal Processing Toolbox с их зависимостями. Для RSMA с LDPC и полного набора
тестов добавьте 5G Toolbox.

Распакуйте **Code → Download ZIP** или выполните `gh repo clone temaSW/ofdm-mimo-matlab`.
Откройте в MATLAB папку с [setup.m](setup.m). Выполняйте `setup` в начале сеанса.

### OFDM без радио (SISO)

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

### MIMO 2×2 с обратной связью

```matlab
cfg = sdr.ofdm.mimoConfig();
mimo = sdr.runExperiment(@ofdmMIMOBench,cfg,SaveResults=true);
disp(mimo.output.metrics)
disp(mimo.output.history)
disp(mimo.artifactPath)
```

В модели доставлено 5 пакетов из 6 (`PayloadsDelivered`), принято 6 ответов
по каналу SISO (`FeedbackAccepted`), включая отрицательный.
`SaveResults=true` записывает конфигурацию, исходники и результат в `results/`.

## Другие модели

После `setup` можно выполнять любую строку отдельно.

| Задача | Команда MATLAB |
| --- | --- |
| Адаптация модуляции | `a = ofdmAdaptiveBench(sdr.ofdm.adaptiveConfig());` |
| MU-MIMO, взаимный канал TDD | `t = ofdmMUTDDBench(sdr.ofdm.muConfig());` |
| MU-MIMO, отчёты о канале в FDD | `f = ofdmMUFDDBench(sdr.ofdm.muFDDConfig());` |
| Быстрый цикл FDD | `u = ofdmMUFastBench(sdr.ofdm.muFastConfig());` |
| RSMA, два абонента | `r = ofdmRSMAOFDMBench(sdr.ofdm.rsmaOFDMConfig());` |

В `t.metrics` и `f.metrics` ожидайте `PayloadsDelivered = [3 3]`, в `r.metrics` —
`Valid = [1 1]`. Общий поток RSMA может отключиться при подборе мощности.

### RSMA с обратной связью FDMA и DATA 256

За 10 циклов синхронная модель с LDPC принимает по 4 отчёта о канале (`CSI`) от каждого абонента.

```matlab
c = sdr.ofdm.rsmaFDMARadioConfig(DataSymbols=256,PipelineDepth=3, ...
    GroupedData=true,IndependentBS=true,ContinuousUE=true, ...
    DurationSeconds=1,ComputeThreads=1);
q = sdr.ofdm.rsmaLiveModel(c,10);
disp(q.metrics)
```

## Окна без радио

Откройте одно окно и нажмите **Старт**. Для завершения нажмите **Стоп**.
Пауза фиксирует только просмотр. У MU и RSMA дождитесь запуска фоновых процессов.

| Режим | Команда MATLAB |
| --- | --- |
| OFDM | `app = ofdmLive(Source="simulation",Adaptive=false);` |
| MU-MIMO | `app = ofdmMUFastLive();` |
| RSMA FDMA | `app = ofdmRSMAFDMALive(ContinuousUE=true);` Оставьте «IQ-модель» |

В окне RSMA режим IQ использует 32 символа DATA. Для 256 используйте код выше.

**Потоковый MIMO 2×2** даже в модели использует MEX. Нужны компилятор C++17
и Communications Toolbox Support Package for Analog Devices ADALM-PLUTO Radio
с libiio. Выберите компилятор командой `mex -setup C++`. Соберите оба модуля
один раз на этом ПК и откройте окно в режиме `simulation`.

```matlab
cc = "";
sdr.buildNativeTransport(CompilerPath=cc);
sdr.buildNativeTransport(Component="nativeUSBTrace",CompilerPath=cc);
app = ofdmMIMOLive(sdr.ofdm.mimoRealtimeConfig(),RememberSettings=false);
```

Если для MinGW нужен явный выбор `g++.exe`, задайте `MW_MINGW64_LOC`
с корнем MinGW и замените первую строку на
`cc = fullfile(getenv('MW_MINGW64_LOC'),'bin','g++.exe');`.

## Если нужен стенд

`ofdmLive()` без `Source` выбирает радио. До **Старт** сверьте модель, прошивку,
серийные номера, частоты и подключение. Для прямого кабеля TX gain ≤ −40 дБ,
цифровой пик ≤ 0,2. Для антенн явно задайте `Radio.Connection="antennas"`.

В MIMO выберите устройства в настройках. Для функции поиска по светодиоду
нужен пароль консоли в `SDR_CONSOLE_PASSWORD`. Для SISO FDD используйте
`ofdmFDDLive(sdr.ofdm.fddConfig(txSerial,rxSerial))` с номерами без `sn:`.
Для MU на трёх ANTSDR E316 нужен `ofdmMUThreeRadioLive(cfg)` с проверенным
профилем, библиотеками и результатом квалификации.

Аппаратная RSMA FDMA требует проверенной тройки E316 Rev.C с прошивкой
v0.38-dirty. `SDR_FDMA_PROFILE` задаёт MAT с `cfg` рядом с каталогами
`mu_runtime_libusb130` и `mu_runtime_fdma_async`. Файлы стенда в репозиторий не входят.

## Самопроверка без SDR

```matlab
setup
results = runtests('tests');
assertSuccess(results)
```
