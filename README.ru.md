# Native Tactics

[English](README.md) · **Русский** · [Сайт](https://nativetactics.github.io/native-tactics/) · [Обсуждения](https://github.com/nativetactics/native-tactics/discussions) · [X](https://x.com/NativeTactics) · [Bluesky](https://bsky.app/profile/nativetactics.bsky.social) · [Mastodon](https://mastodon.social/@nativetactics) · [YouTube](https://www.youtube.com/@nativetacticsapp) · [Reddit](https://www.reddit.com/user/NativeTactics) · [r/NativeTactics](https://www.reddit.com/r/NativeTactics) · [Discord](https://discord.gg/eWP6amZnX4)

![Native Tactics](docs/social-preview.png)

Native Tactics — мастер и лаунчер для macOS, который собирает автономные нативные приложения Mac (`.app`) из ваших собственных дампов Switch 1 (`.nsp`/`.xci`/`.nsz`/`.xcz`) и Switch 2 (`.nup` / распакованный дамп). **[seedds/nxnative](https://github.com/seedds/nxnative) (лицензия MIT, Metal 4) — основной движок сборки по умолчанию** для всех игр Switch 1 и Switch 2, с установкой и обновлением в один клик и встроенным слоем патчей `nt-host` в **Настройки → Движки**.

Включает локальную библиотеку игр с фильтром **Все игры / Switch 1 / Switch 2**, ярлыками, достижениями, импортом сохранений в один клик, менеджером модов `romfs-overlay`, быстрым обновлением хоста без пересборки шейдеров, подписанными автообновлениями (Sparkle), офлайн-отчётами диагностики и опциональной синхронизацией сохранений и достижений через iCloud Drive и Google Диск для Mac. Ключи и прошивка по умолчанию остаются на вашем Mac. Для нескольких Mac есть необязательное зашифрованное хранилище с мастер-паролем.

![Библиотека Native Tactics](docs/library-preview.png)

Это независимый проект. Он не связан с Nintendo, а также с авторами `nxnative`, `MacNativeGames` и `steamac`, кроме использования их открытых движков и заимствования инженерных идей.

В репозитории **нет** игр, ключей шифрования, прошивки и сохранений. Их нужно взять со своей консоли и из своих покупок.

Поддержать: [Boosty](https://boosty.to/nativetactics)

### Текущая сборка: [v0.4.39](https://github.com/nativetactics/native-tactics/releases/latest)

**Что изменилось в 0.4.39**

Полка запоминает выбранную игру при изменении библиотеки. Если ни одна игра не выбрана, первое нажатие кнопки подтверждения выделяет первую видимую карточку без запуска игры. Если подключены два геймпада, полка обрабатывает повторные движения левого стика каждого геймпада независимо. При изменении карточки во время облачной синхронизации сохраняются свежие изменения избранного и времени игры. Время сеанса учитывается, даже если игру скрыли с полки до выхода из неё.

Перед быстрым обновлением игры лаунчер повторно проверяет выбранный источник. Если источник изменился, операция остановится, чтобы вы могли заново выбрать способ обновления. В комплект входят [nxnative eeb4d2e2d](https://github.com/seedds/nxnative/commit/eeb4d2e2d5061401ec06951b5b29f3e81cee6ca5) и 272 патча Native Tactics. При совпадении входных данных сборка может повторно использовать проверенные файлы. **Лаунчер можно обновить без пересборки игр.** Чтобы применить новый движок к конкретной игре, обновите её отдельно.

**Обновления движка.** В разделе **Настройки → Движки** можно проверить наличие [подписанного комплекта](docs/engine-kits.md). В него входят nxnative, наши патчи и совместимый переводчик шейдеров. Можно вернуться к прежнему движку. Установленные игры сохраняют свою версию до обновления каждой игры в библиотеке.

**Сборка остановилась в 0.4.27?** Обновите лаунчер и повторите сборку в той же рабочей папке. Если не хватает модулей Python, выберите **Настройки → Движки → Проверить Python для сборки → Установить модули для сборки**. Native Tactics загрузит пакеты с PyPI в отдельное окружение. Рекомендуем Python 3.14 для Apple Silicon. Для терминала используйте `"/Applications/Native Tactics.app/Contents/MacOS/NativeTactics" --cli --install-build-modules`.

Готовые игры на 0.4.27 ради этого исправления пересобирать не нужно. Для Mario + Rabbids Kingdom Battle 1.9 см. [настройку мыши и ограничения камеры](nt-host/README.md#kingdom-battle-mouse-controls).

Скачайте [`.dmg` или `.zip`](https://github.com/nativetactics/native-tactics/releases/latest) со страницы релизов GitHub или установите через Homebrew ниже.

- **Установка движка `nxnative` в один клик** (**Настройки → Движки**): скачивает проверенную совместимую ревизию `seedds/nxnative`, автоматически применяет встроенный слой патчей `nt-host`, поддерживает автопоиск.

### 11 проверенных игр на `nxnative`

- **Проверенная игра Switch 2 на `nxnative`:**
  - **Stellar Blade Complete Edition** (`0400341027E14000`, Switch 2 `.nup`): **60 fps** на Apple Silicon, профили графики UE4 PC High (`1080p`) / PC Ultra (`1440p`) и мост мышь macOS → Switch 2 Joy-Con 2 Mouse.
- **Проверенные игры Switch 1 на `nxnative` (собраны и проверены как автономные Mac `.app`):**
  - **Mario + Rabbids Kingdom Battle** и **Sparks of Hope**: **60 fps**, 1080p/1440p, нативное управление мышью и клавиатурой + прокрутка трекпадом, DualSense.
  - **Red Dead Redemption** (1.0.7): **60 fps**, нативный масштаб отрисовки (`0.5×–1.5×`), управление мышью и клавиатурой (обзор/прицел, меню, колесо оружия, карта), динамические подсказки DualSense/К+М ([демо](https://youtu.be/B77meSEGNVI)).
  - **XCOM 2 Collection** (`p0`/`p1`/`p2` War of the Chosen): многопрограммный Mac `.app` с нативным управлением мышью и клавиатурой.
  - **NARUTO X BORUTO Ultimate Ninja STORM CONNECTIONS** (EU 1.7.0): **60 fps**, масштаб отрисовки `720p/900p/1080p`, DualSense (виброотдача, тачпад, подсветка), живое переключение подсказок PlayStation/К+М/Switch и кнопки подтверждения в меню.
  - **LEGO City Undercover** (Europe, 1.0.3) — штатные 30 FPS, раскладка PlayStation для меню включается отдельно.
  - **Astral Chain**, **Bayonetta 3**, **NieR:Automata**, **Super Smash Bros. Ultimate**: собраны, подписаны и проверены на `nxnative`.
- **Импорт сейва в один клик** (`Сохранения ▸`): JKSV, Checkpoint, папка сохранений Ryujinx или `.zip`, с автоматическим бэкапом текущего сейва.

### Статус и обратная связь
- **Движок по умолчанию:** `seedds/nxnative` используется по умолчанию для всех дампов Switch 1 и Switch 2 — любой поддерживаемый `nxnative` дамп собирается напрямую без дополнительных флагов.
- Сетевая игра по LAN ещё в разработке.
- **Сообщество:** [r/NativeTactics](https://www.reddit.com/r/NativeTactics) — отзывы тестеров и сообщения об ошибках.
- Если вы нашли баг или хотите предложить улучшение — пожалуйста, напишите в **[r/NativeTactics](https://www.reddit.com/r/NativeTactics)** или в **[GitHub Issues](https://github.com/nativetactics/native-tactics/issues)**! К сообщению удобно приложить очищенный офлайн-отчёт из **Настройки → Общие → Диагностика → Собрать отчёт диагностики…** (личные пути и ключи туда не попадают).

### Поддержать

Native Tactics — бесплатный проект с открытым исходным кодом. Если он вам полезен, вы можете поддержать разработку на [Boosty](https://boosty.to/nativetactics).

### Благодарности и используемые проекты
- **[seedds/nxnative](https://github.com/seedds/nxnative)** (лицензия MIT) — основной нативный движок трансляции Switch / Switch 2 и Metal 4.
- **[ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (лицензия MIT) — поддержка прежнего движка и база оверлеев.
- **[fxgl/steamac](https://github.com/fxgl/steamac)** — источник инженерных идей, реализованных с нуля.
- **Kenney** — глифы кнопок геймпада и клавиатуры (см. `Kenney-License.txt` в папке глифов).

### Установка через Homebrew

```sh
brew install --cask nativetactics/tap/native-tactics
```

*(Поскольку подпись локальная ad-hoc, если macOS заблокирует первый запуск — выполните `xattr -cr "/Applications/Native Tactics.app"`.)*

### Требования

- **Лаунчер** (Native Tactics.app): Apple Silicon, macOS 14 или новее. Для сборки лаунчера из исходников также нужен Swift 5.9+.
- **Сборка и запуск игровых .app:** оба движка используют Metal 4 и требуют macOS 26 или новее на Apple Silicon. На macOS 14 или 15 лаунчер ставится и открывается, но собрать или запустить игру нельзя.
  - [seedds/nxnative](https://github.com/seedds/nxnative): macOS 26.6 или новее и Xcode 27.2.
  - [MacNativeGames](https://github.com/ly05010419/MacNativeGames) (дополнительно): macOS 26 или новее.

### Сборка из исходников

Нужны macOS 14+ и Swift 5.9+ (собирается только лаунчер).

```sh
git clone https://github.com/nativetactics/native-tactics.git
cd native-tactics
./scripts/package_app.sh
```

Приложение появится в `dist/Native Tactics.app`. Только бинарник:

```sh
swift build -c release
```

Для теста без второго значка лаунчера укажите новую папку внутри `.noindex`. Сборщик использует соседнюю библиотеку `NativeTacticsData`, если путь к данным не задан явно. Для следующих проверок используйте тот же сборщик. По окончании удалите только `BuildTool.noindex` и сохраните нужные данные библиотеки.

```sh
mkdir -p .build/tests.noindex
./scripts/package_app.sh --test-cli "$PWD/.build/tests.noindex/run"
.build/tests.noindex/run/BuildTool.noindex/Contents/MacOS/NativeTactics --cli --self-test
```

### Быстрая выгрузка игр в облако (опциональный `rclone`)

Для первой резервной копии игры используйте локальную папку синхронизации. Оставьте поле адреса rclone пустым, пока архив не появится в библиотеке. После этого через rclone можно скачать архив или подтвердить его замену. Пакетная выгрузка пропускает прямую передачу через rclone.

Крупные архивы игр (10–26 ГБ) выгружаются и скачиваются значительно быстрее и надёжнее через [rclone](https://github.com/rclone/rclone): в обход macOS FileProvider, с поддержкой 70+ сервисов, включая Google Диск, OneDrive, Dropbox, S3, SFTP, Яндекс.Диск и экспериментальный iCloud Drive.

В *Настройки → Ключи и облако* можно установить rclone и подключить Google Диск кнопкой **Connect Google Drive**, либо опционально подключить iCloud Drive (экспериментально в rclone, нужны Apple ID и 2FA). Настроенный remote отмечается значком Connected. Размер части по умолчанию Auto (подбирается под провайдера); его можно задать вручную (`8 MB`–`128 MB`).

Если remote rclone уже есть, укажите в той же панели что-то вроде `gdrive:Native Tactics/Apps` или `icloud:Native Tactics/Apps`.

### Исправление клавиатуры в nxnative

[Патч исходников](Resources/tools/nxnative/key-aliases.patch) сохраняет действие
до отпускания обеих назначенных ему клавиш. Он применяется к адаптированному
хосту Native Tactics с уже внесёнными правками ввода macOS.
В дереве этого хоста выполните `git apply --check <путь-к-патчу>` и
`git apply <путь-к-патчу>`, затем пересоберите приложение игры из своего дампа.
Обновление мастера через Homebrew не пересобирает уже установленные игры.
