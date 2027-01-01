# Credits

forge-models is AGPL-3.0-or-later (`LICENSE.AGPL-3.0`).

## Odysseus

The files below are translated to Rust and changed from **Odysseus**
(https://github.com/odysseus-dev/odysseus), commit
`2594a67203c5e529377a0448d09e05ce5544e97b`, AGPL-3.0-or-later. Each says so at
its top. `catalog.rs`, `lib.rs` and `main.rs` are Forge's own.

| File in `src/` | From |
|---|---|
| `fit.rs` | `services/hwfit/fit.py`, `services/hwfit/models.py` |
| `kv_cache.rs` | `services/hwfit/kv_cache.py` |
| `profiles.rs` | `services/hwfit/profiles.py` |
| `hardware.rs` | `services/hwfit/hardware.py` |

`tests/fixtures/odysseus.json` records what those files answered, for
comparison.

`library.rs` is Forge's own; `score.rs` is from `services/hwfit/fit.py` too.

## llmfit

Odysseus' hwfit is itself adapted from **llmfit**
(https://github.com/AlexsJones/llmfit), whose notice is kept here:

    MIT License
    
    Copyright (c) 2026 Alex Jones
    
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:
    
    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.
    
    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
