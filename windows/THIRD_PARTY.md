# Сторонний код в MU Station

Криптография MU Link (`windows/link/`). Версии закреплены точно в `package.json`; новая версия — только вместе с прогоном
`tests/link/crypto-v2.test.cjs` в Node и в Electron.

| Пакет | Версия | Зачем | Лицензия |
|---|---|---|---|
| `@noble/curves` | 1.9.8 | ristretto255 для CPace (`link/cpace.js`) | MIT, Copyright (c) 2022 Paul Miller (https://paulmillr.com) |
| `@noble/ciphers` | 1.3.0 | только ChaCha20-Poly1305 (`link/aead.js`): в Electron `node:crypto` его не умеет | MIT, Copyright (c) 2022 Paul Miller (https://paulmillr.com) |
| `@noble/hashes` | 1.8.2 | зависимость `@noble/curves` | MIT, Copyright (c) 2022 Paul Miller (https://paulmillr.com) |

## MIT

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the “Software”), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
