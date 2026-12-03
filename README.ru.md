# Native Tactics

[English](README.md) · **Русский** · [Сайт](https://nativetactics.github.io/native-tactics/) · [Обсуждения](https://github.com/nativetactics/native-tactics/discussions) · [X](https://x.com/NativeTactics) · [YouTube](https://www.youtube.com/@nativetacticsapp) · [Reddit](https://www.reddit.com/user/NativeTactics)

![Native Tactics](docs/social-preview.png)

Native Tactics — мастер и лаунчер для macOS, который собирает нативное приложение Mac из вашего собственного дампа игры. Основной движок — [seedds/nxnative](https://github.com/seedds/nxnative) (лицензия MIT, Metal 4), плюс дополнительная поддержка [ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames) (лицензия MIT). Это тестовая сборка: **пока проверен один профиль**, и сейчас он работает на движке MacNativeGames. У nxnative есть поддержка дампов Switch 2, но мы такой тайтл в Native Tactics ещё не тестировали.

Включает локальную библиотеку игр с ярлыками, достижения, удалённую игру по локальной сети для второго игрока (скоро), офлайн-отчёты диагностики и опциональную синхронизацию сохранений и достижений через iCloud Drive и Google Диск для Mac. Ключи и прошивка по умолчанию хранятся только на этом Mac в зашифрованном хранилище со связкой ключей (AES-256-GCM). Для нескольких Mac есть опциональный клиентский сейф: PBKDF2-HMAC-SHA256 (600 000 итераций) + AES-256-GCM, мастер-фраза не короче 12 символов.

![Библиотека Native Tactics](docs/library-preview.png)

Это независимый проект. Он не связан с Nintendo, а также с авторами `nxnative`, `MacNativeGames` и `steamac`, кроме использования их открытых движков и заимствования инженерных идей.

В репозитории **нет** игр, ключей шифрования, прошивки и сохранений. Их нужно взять со своей консоли и из своих покупок.
Поддержать: [Boosty](https://boosty.to/nativetactics)

### Текущая сборка: [v0.4.16](https://github.com/nativetactics/native-tactics/releases/tag/v0.4.16)
- **60 fps в 1080p** в Mario + Rabbids Kingdom Battle.
- Управление **мышью и клавиатурой**, плюс поддержка **DualSense**.
- **Импорт сейва в один клик** (`Saves ▸`): JKSV, Checkpoint, папка сохранений Ryujinx или `.zip`, с автоматическим бэкапом текущего сейва.

**Ищем тестеров!** Если у вас Mac на Apple Silicon и своя копия игры, присоединяйтесь к [теме для тестеров в r/macgaming](https://www.reddit.com/r/macgaming/comments/1y90sky/looking_for_testers_mario_rabbids_kingdom_battle/).

### Статус и обратная связь
- Профиль и ПК-управление для **Mario + Rabbids Kingdom Battle всё ещё находятся в активном тестировании** (редкие экраны, отдельные места DLC, второй игрок на DualSense). Сетевая игра по LAN скоро появится, пока она не готова.
- Если вы нашли баг или хотите предложить улучшение — пожалуйста, напишите в **[GitHub Issues](https://github.com/nativetactics/native-tactics/issues)**! К сообщению удобно приложить очищенный офлайн-отчёт из **Settings → General → Diagnostics → Collect Diagnostic Report…** (личные пути и ключи туда не попадают).

### Благодарности и используемые проекты
- **[seedds/nxnative](https://github.com/seedds/nxnative)** (лицензия MIT) — основной нативный движок трансляции Switch / Switch 2 и Metal 4.
- **[ly05010419/MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (лицензия MIT) — поддержка прежнего движка и база оверлеев.
- **[fxgl/steamac](https://github.com/fxgl/steamac)** — источник инженерных идей, реализованных с нуля на Swift/Python (чеки сборки `.inputs.json`, валидатор `Localizable.xcstrings`, сводка `GamePerfStats`, иконка `AppIcon.icon`, офлайн-отчёты диагностики с очисткой личных данных).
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

### Быстрая выгрузка игр в облако (опциональный `rclone`)

Крупные архивы игр (10–26 ГБ) выгружаются значительно быстрее и надёжнее через [rclone](https://github.com/rclone/rclone) (в обход macOS FileProvider, 4 параллельных потока, докачиваемые части по 128 МБ; поддерживается 70+ сервисов: Google Диск, OneDrive, Dropbox, S3, SFTP, Яндекс.Диск и экспериментальный iCloud Drive):

- **Google Диск (рекомендуется, 1 команда):** `rclone config create gdrive drive scope=drive` → укажите `gdrive:Native Tactics/Apps` в *Настройки → Ключи и облако*.
- **iCloud Drive (экспериментально в rclone, нужен Apple ID + 2FA):** `rclone config create icloud iclouddrive` → укажите `icloud:Native Tactics/Apps`.

### Исправление клавиатуры в nxnative

[Патч исходников](Resources/tools/nxnative/key-aliases.patch) сохраняет действие
до отпускания обеих назначенных ему клавиш. Он применяется к адаптированному
хосту Native Tactics с уже внесёнными правками ввода macOS.
В дереве этого хоста выполните `git apply --check <путь-к-патчу>` и
`git apply <путь-к-патчу>`, затем пересоберите приложение игры из своего дампа.
Обновление мастера через Homebrew не пересобирает уже установленные игры.
