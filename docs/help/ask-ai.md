---
title: Change text with AI
questions:
  - Use AI in Kiri
  - Translate the selected text
  - Correct or shorten a text
  - Use my own OpenAI compatible server
  - Turn off AI
  - Change several files at once with AI
phrases: ai, artificial intelligence, llm, copilot, chatgpt, language model, prompt, rewrite, summarize, summary, fix spelling, grammar, translate, apple intelligence, foundation models, ollama, llama.cpp, lm studio, openai, api key, local model
command: askAI
related: [privacy, format, multi-caret, not-in-kiri]
---

# Change text with AI

Select text, press {askAI} and say what to do, such as "translate to English". Without a selection, Kiri asks about the whole document.

You see the change first. **Accept** makes it, and one undo takes it back. **Discard** keeps your text. Models make mistakes, so read it.

Settings ▸ AI has three choices:

- **Off**
- **Apple's model:** your text stays on this Mac. It needs Apple Intelligence.
- **My server:** any OpenAI compatible API. Kiri sends it your request and the text. In an open folder, the model can also read files and propose changes. It never sees hidden files or files that git ignores.

Ask AI does not work in files opened with sudo.
