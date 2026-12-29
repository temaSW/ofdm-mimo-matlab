# OFDM, MIMO и RSMA на SDR в MATLAB

Подключите SDR по USB к одному ПК. Профиль ANTSDR — E316 Rev.C,
прошивка `v0.38-dirty`, native IIO (в коде `"pluto"`).
Окна открываются без передачи.

## Антенны для MU-MIMO и RSMA

| Инв. № | Роль | Разъёмы для антенн |
| --- | --- | --- |
| **6118** | UE | RX1, TX/RX1 |
| **6117** | BS | Все четыре — RX1, TX/RX1, RX2, TX/RX2 |
| **6114** | UE | RX1, TX/RX1 |

Сверьте маркировку разъёмов. UE1 и UE2 определяйте по серийным номерам в `cfg`.

![Разъёмы E316 для восьми антенн](docs/e316.svg)

**До старта** сверьте частоты и усиления.
Для прямого кабеля нужен профиль `"cable"`, TX gain ≤ −40 дБ и цифровой пик ≤ 0,2.

## Подготовка

1. Установите MATLAB R2024b (Windows x64), Communications Toolbox, Signal
   Processing Toolbox и **Communications Toolbox Support Package for Analog
   Devices ADALM-PLUTO Radio** с libiio. Для RSMA и тестов нужен 5G Toolbox.
2. Выполните `gh repo clone temaSW/ofdm-mimo-matlab`. В MATLAB начните
   сеанс с `setup` из корня проекта.
3. Для 1–2 SDR выберите компилятор C++17 через `mex -setup C++` и соберите MEX.
   Для [трёх SDR](#три-e316) пропустите сборку и установите MEX стенда.

```matlab
cc = "";
sdr.buildNativeTransport(CompilerPath=cc);
sdr.buildNativeTransport(Component="nativeUSBTrace",CompilerPath=cc);
```

Для MinGW с `MW_MINGW64_LOC` замените первую строку на
`cc = fullfile(getenv('MW_MINGW64_LOC'),'bin','g++.exe');`.

Проверьте `Serial` плат по USB без передачи.

```matlab
radios = sdr.scanNativeUSB();
disp(struct2table(radios))
```

Для 1–2 SDR введите `Serial` передатчика A без `sn:`.

```matlab
a = string(input('Serial A: ','s'));
```

## Один SDR · OFDM

На Pluto подключите антенны к TX и RX, на E316 — к TX/RX1 и RX1.

```matlab
cfg = sdr.ofdm.config("antennas");
cfg.Radio.RadioID = "sn:" + a;
cfg.Radio.RateConversion = "pluto";
app = ofdmLive(cfg,Source="pluto",MaxSeconds=10);
```

На вкладке **Настройки OFDM и радио** сверьте частоту (по умолчанию 2482 МГц).
Нажмите **Старт**. При приёме появятся созвездие и SNR.

## Два E316 · SISO FDD или MIMO

Введите `Serial` приёмника B. По умолчанию DATA на 2482 МГц, ответ на 2442 МГц.

```matlab
b = string(input('Serial B: ','s'));
```

**SISO FDD** — на обеих платах TX/RX1 и RX1.

```matlab
pair = sdr.ofdm.fddConfig(a,b,Seconds=10);
app = ofdmFDDLive(pair);
```

В общем окне нажмите **Старт пары**.

**MIMO 2×2** — на A подключите TX/RX1, TX/RX2 и RX1, на B — RX1, RX2 и TX/RX1.

```matlab
cfg = sdr.ofdm.mimoRealtimeConfig();
cfg.Mode = "pluto";
cfg.Radio.RadioID = "sn:" + a;
cfg.PeerRadioID = "sn:" + b;
app = ofdmMIMOLive(cfg,RememberSettings=false);
```

Выберите **USB — локальные SDR** и **Оба на этом ПК**.
На вкладке **Радио** сверьте номера и частоты, нажмите **Старт**.
В обоих режимах проверяйте CRC на B и подтверждения ACK на A.

## Три E316

Файлы стенда не входят в репозиторий. Установите
проверенный `nativeTransport.mexw64` в `src/+sdr/`. Рядом с MAT-профилем
(переменная `cfg`) нужен каталог `mu_runtime_libusb130`, для RSMA ещё
`mu_runtime_fdma_async` с `fdma-backend.json`. Выберите MAT и сверьте роли с USB.

```matlab
[f,d] = uigetfile('*.mat');
assert(~isequal(f,0))
profile = fullfile(d,f);
s = load(profile,'cfg');
disp(struct2table(s.cfg.Fast.Nodes.Devices))
```

### MU-MIMO

Нужен допуск по измерению хвоста TX для этих плат, исходников, MEX и DLL.
Допуск MU от 10.12.2026 не подходит для текущей сборки RSMA.

```matlab
cfg = sdr.ofdm.muFastThreeRadioFullConfig(s.cfg,DurationSeconds=5);
cfg.Fast.RuntimeRoot = string(fullfile(d,'mu_runtime_libusb130'));
cfg.Mode = "pluto";
app = ofdmMUThreeRadioLive(cfg);
```

В окне **Настройки / SDR** укажите путь к MAT допуска и нажмите **Применить**.
Выберите **USB / RF** → **Старт**. Проверьте DATA и ACK обоих UE.

### RSMA FDMA с двумя абонентами

**ContinuousUE, DATA 256** требует закреплённой тройки E316.

```matlab
setenv('SDR_FDMA_PROFILE',profile)
app = ofdmRSMAFDMALive(ContinuousUE=true);
```

Выберите **RF · 3 SDR**, пару DL/UL (по умолчанию 2482/2462 МГц)
и длительность, например 3 с.
Смените v9 на **Защита Private + доли Common · v10** и проверьте формат.

```matlab
c = app.RadioConfig();
assert(sdr.ofdm.rsmaFrameLayout(c).WireVersion == 10)
```

Нажмите **Старт RF**. Подготовка может занять несколько минут.
Проверьте CSI, статусы обоих UE и счётчики **CRC OK**.

## Остановка

Нажмите **Стоп** или **Stop**, для FDD — **Stop обоих**. Дождитесь
освобождения SDR. Пауза фиксирует только просмотр. После RSMA
генераторы TX LO остаются включёнными. Результаты MIMO, MU и RSMA — в `results/`.

[Модели и тесты без радио](MODELS.md)
