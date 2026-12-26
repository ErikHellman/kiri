---
title: Find with regular expressions
questions:
  - Use regex in find
  - Find all lines that end with a number
  - Use capture groups in replace
  - Search with a pattern or wildcard
phrases: regular expression, regexp, pattern, wildcard, digits, capture group, backreference, $1, \d, multiline
command: findAndReplace
related: [find, multi-caret]
---

# Find with regular expressions

Press {find} and turn on regular expressions in the find bar. Some useful patterns:

| Pattern | Finds |
|---|---|
| `\d+` | A number |
| `^\s*$` | An empty line |
| `error.*` | From "error" to the end of the line |
| `cat\|dog` | One of the two words |
| `\bset\b` | The whole word "set" |

![The find bar with a regular expression. All numbers before mg have a color](images/regex.webp)

In the replacement, `$1` is the text of the first group. To change "Last, First" to "First Last", find `(\w+), (\w+)` and replace it with `$2 $1`.
