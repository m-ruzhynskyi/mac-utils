# Код upstream

Скопійовано без змін; свої правки сюди не вносити.

| Папка | Звідки | Коміт | Ліцензія |
|---|---|---|---|
| `moonlight-common-c` (`src`) | https://github.com/moonlight-stream/moonlight-common-c | `97dd7dd7e84e733e4e8e618ccaef98a501f8e96c` | GPL-3.0 |
| `moonlight-common-c/enet` | https://github.com/cgutman/enet | `dc2b340ad5014bdda041b331a118410569475e04` | MIT |
| `moonlight-common-c/nanors` | https://github.com/sleepybishop/nanors | `5438d0e7a3740edd3986b3d844a0988113bfa228` | MIT |

Коміт moonlight-common-c — той самий, на який вказує основна гілка moonlight-qt станом на 20.12.2026.
З enet і nanors узято лише файли, потрібні для збірки, та їхні ліцензії.

Оновлення: `./scripts/vendor.sh <коміт moonlight-common-c>`, потім збірка й тести.
