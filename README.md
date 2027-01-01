# Qwen Chat

A small Mac chat app for language models that run on this Mac. It works with no internet connection: the app blocks all network access except to model servers on the Mac itself, and chats are saved locally.

This is an unofficial personal project. It is not affiliated with or endorsed by Alibaba or the Qwen team; it only runs their openly released models on your own machine.

![A conversation in Qwen Chat](conversation.png)

## Models

Pick the model from the menu in the header, or with ⌘1 and ⌘2.

| Model | Runs on | Good for |
|---|---|---|
| Qwen 3.5 9B | [Ollama](https://ollama.com) (`qwen3.5:9b`) | Quick questions; light on memory and battery |
| Qwen4 35B | [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) (`qwen4-q3`) | Harder questions; uses most of a 24 GB Mac's memory |

![The model menu](models.png)

Only one model is kept in memory. Switching unloads the other one first, and quitting the app stops any model server it started, including after a crash or force quit.

## Setup

- **Qwen 3.5 9B:** install Ollama in `/Applications` and run `ollama pull qwen3.5:9b`.
- **Qwen4 35B:** install LiteRT-LM so that `~/.local/bin/litert-lm` exists (`uv tool install litert-lm-nightly`), then import the model under the name `qwen4-q3`:

  ```bash
  litert-lm import --from-huggingface-repo litert-community/Qwen4-35B-A3B qwen4-35b-a3b-q3.litertlm qwen4-q3
  ```

  On a 24 GB Mac, limit the context in `~/.litert-lm/config.json`. The model's own default of 256K does not fit and makes replies take minutes.

  ```json
  {
    "default": { "backend": "gpu", "vision_backend": "gpu" },
    "models": { "qwen4-q3": { "max_num_tokens": 32768 } }
  }
  ```

The app starts each server itself. If the Ollama app or `litert-lm serve` is already running on its standard port, the app uses that and leaves it running.

## Build

Requires the Xcode command line tools.

```bash
./build.sh
```

This writes `build/Qwen Chat.app`. To build somewhere else, set `APP_DEST` to an absolute path:

```bash
APP_DEST="$HOME/Applications/Qwen Chat.app" ./build.sh
```

## Test

```bash
./build.sh --test
```

This builds `Test.app`, opens it, asks both models a few questions, switches between them, and checks that history is saved. It needs both models installed and takes a minute or two. It also refreshes the screenshots in this folder.

## Files

- `Chat.swift`: the app window, the two model servers, and chat history storage.
- `index.html`, `app.js`, `app.css`: the interface, shown in a web view.
- `test.js`: the self-test, added to the interface only in test builds.
- `Icon.swift`: draws the app icon into `QwenChat.iconset`.

## License

[MIT](LICENSE). The models are not part of this repository and come with their own licenses.
