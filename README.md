# submaxxing bar

menu bar meters for your claude, codex, cursor and antigravity limits.

```sh
curl -fsSL https://raw.githubusercontent.com/jakesciotto/submaxxing-bar/main/install.sh | bash
```

## cursor

cursor encrypts its sign-in token. the app waits for you to click refresh, then macOS asks about "Cursor Safe Storage".

- allow: one prompt each time the app launches. pick this one.
- always allow: no more prompts, but any process you run can then read cursor's key, and every secret cursor stores, through `security`.
- deny: no more prompts until you click refresh.

## verify

github actions builds and attests every release. if the github cli is installed and logged in, the installer checks the attestation. to check by hand:

```sh
gh attestation verify SubmaxxingBar.zip --repo jakesciotto/submaxxing-bar
```
