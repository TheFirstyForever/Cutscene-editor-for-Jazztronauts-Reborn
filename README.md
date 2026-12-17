# Cutscene Editor for Jazztronauts Reborn

Редактор катсцен и keyframe-анимаций для Garry's Mod, разработанный
для геймода **Jazztronauts Reborn**. Работает и в **sandbox** —
можно авторить и отлаживать сцены без запуска геймода.

## Возможности

- **Редактор катсцен** (`jazz_reb_cs_editor`): дорожки с блоками
  (анимации, диалоги, камера, эффекты), Blender-подобный интерфейс,
  живой превью сцены прямо в мире.
- **Редактор анимаций**: keyframe-редактор поз/эмоций актёров —
  открывается кнопкой «◆ Редактор анимации» или даблкликом по
  anim-блоку на дорожке.
- **Клиентский рантайм**: сцены исполняются полностью на клиенте,
  сервер решает только когда стартовать их и помечает просмотры.
- **Белая комната G-Man**: whitedoor-эффект «чистой» комнаты за
  дверью (inside-out рендер, белый вакуум внутри).
- **Материалы**: `jazz_reborn/whiteroom` (глухой белый) и
  `jazz_reborn/whiteglow` (HDR-свечение-ореол) добавлены в список
  инструмента «Материал» — доступны и дубликаторам.

## Установка

Положить папку в `garrysmod/addons/`:

```
garrysmod/addons/Cutscene-editor-for-Jazztronauts-Reborn/
```

### Требования

- **Оригинальный Jazztronauts** (workshop-аддон) должен быть
  смонтирован — модели котов, звуки и часть изображений берутся
  из него.
- Редактор живёт в геймодах `jazztronauts` и `sandbox`. В прочих
  геймодах планировщик уснёт стабом — открыть окно можно будет,
  но работать он не начнёт.

## Команды

| Команда | Что делает |
|---|---|
| `jazz_reb_cs_editor` | открыть/закрыть редактор катсцен |
| `jazz_reb_cs_play <id>` | запустить сцену по id (через сервер) |
| `jazz_reb_cs_play_local <id>` | запустить сцену локально (тест) |
| `jazz_reb_cs_stop` | остановить текущую сцену |

## Состав

- `lua/jazz_reb_cutscene/` — модуль: редактор, anim-окно, рантайм,
  диалоговый UI, whitedoor, формат сцен, серверный диспетчер.
- `lua/autorun/` — зависимости: `aa_sched` (планировщик + шрифты),
  `sh_classreg` (реестр энтитей), `sv_netlimit` (сетевые приёмники),
  `sh_whiteroom_mat` (регистрация материалов в Material-инструменте).
- `materials/jazz_reborn/` — `whiteroom.vmt`, `whiteglow.vmt`.
- `resource/fonts/` — Inter, Underdog, Toyz.

## Лицензия

GPL-3.0 — см. [LICENSE](LICENSE). Шрифт Inter — OFL
(`resource/fonts/INTER-OFL.txt`).

---

*English summary: a cutscene + keyframe-animation editor addon for
Garry's Mod, built for the Jazztronauts Reborn gamemode and also
working in sandbox. Requires the original Jazztronauts workshop
addon mounted. Drop into `garrysmod/addons/`. Licensed GPL-3.0.*
