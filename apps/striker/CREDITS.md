# Credits

Striker is GPL-3.0-or-later. The files below are translated to Rust and changed
from **Odysseus** (https://github.com/odysseus-dev/odysseus), commit
`2594a67203c5e529377a0448d09e05ce5544e97b`, and are AGPL-3.0-or-later
(`LICENSE.AGPL-3.0`). Each says so at its top. The program as a whole is
`GPL-3.0-or-later AND AGPL-3.0-or-later`.

| File in `core/src/odysseus/` | From |
|---|---|
| `answers.rs` | `src/clean_agent_preview.py`: `contentless_final_response`, `action_promise_response`, `claims_completion`, `thinking_runaway`, `today_line` |
| `hint.rs` | `src/clean_agent_preview.py`: `_schema_argument_hint` |
| `passages.rs` | `src/search_passages.py`: `search_excerpt` |

`core/src/odysseus/mod.rs` only declares these and is Striker's own.

Odysseus's acknowledgments say that some of its agent-loop patterns were
adapted from **opencode** (https://github.com/anomalyco/opencode), without
naming the files, so its notice is kept here:

    MIT License
    
    Copyright (c) 2025 opencode
    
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
