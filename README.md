<p align="center"><img src="package/core.png" width="96" alt="Core"></p>

# Core

[English](README.en.md)

VPN для всего iPhone и iPad с джейлбрейком, от iOS 4.3 до современных версий.

## Что умеет

- **WARP**: WireGuard, AmneziaWG и MASQUE
- **VLESS**, в том числе Reality, а также Hysteria2, TUIC, AnyTLS и ShadowTLS
- **Tor** с мостами obfs4, Snowflake, meek и другими
- **Обход** блокировок без сервера
- подписки, импорт ссылок и QR-кодов, публичные серверы
- правила для сайтов, приложений и сетей Wi-Fi
- общий доступ к VPN для других устройств
- управление из терминала командой `onegram-core`
- автоматическое обновление из релизов GitHub

Интерфейс на русском и английском.

## Установка

Добавьте в Cydia, Sileo или Zebra репозиторий

```
https://illyagif-repo.pages.dev
```

и установите пакет **Core**.

| Пакет | Джейлбрейк | iOS | Процессоры |
| --- | --- | --- | --- |
| `iphoneos-arm` | rootful | 4.3 и новее | armv7, arm64 |
| `iphoneos-arm64` | rootless | 15.0 и новее | arm64 |

## Сборка

Нужны Linux, `make`, `dpkg-deb` и [Theos](https://theos.dev) с тулчейном для Linux и SDK iOS 6.1, 10.3 и 13.7 в `$THEOS/sdks`.

```
make -j4
```

Готовые пакеты появятся в `build/`. Если Theos лежит не в `~/theos`, укажите путь: `make THEOS=/путь/к/theos`.

`make release` дополнительно создаёт `build/core-update.txt`: подписанное описание версии, по которому Core обновляется сам. Нужен ключ Ed25519, путь к нему задаёт `UPDATE_KEY`, открытая часть ключа записана в `shared/OGUpdateManifest.c`.

## Как устроен проект

| Папка | Что внутри |
| --- | --- |
| `app` | приложение |
| `client` | связь приложения со службой |
| `service` | служба, которая держит подключение |
| `helper` | помощник с правами root: сетевой интерфейс и маршруты |
| `engine` | протоколы |
| `extension` | системный VPN для новых iOS |
| `safari` | современный TLS для старого Safari |
| `statusbar` | значок режима в строке состояния |
| `platform`, `shared` | общий код |
| `package` | файлы пакета |
| `third_party` | сторонние библиотеки |

## Лицензия

[GPL-3.0](LICENSE). Лицензии сторонних библиотек перечислены в [NOTICE](NOTICE).
