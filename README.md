# submaxxing bar

menu bar meters for your claude, codex, cursor, antigravity and openrouter limits.

```sh
curl -fsSL https://raw.githubusercontent.com/jakesciotto/submaxxing-bar/main/install.sh | bash
```

## cursor

cursor encrypts its sign-in token. the app waits for you to click refresh, then macOS asks about "Cursor Safe Storage".

- allow: one prompt each time the app launches. pick this one.
- always allow: no more prompts, but any process you run can then read cursor's key, and every secret cursor stores, through `security`.
- deny: no more prompts until you click refresh.

## openrouter

paste an api key into settings. the bar shows the key's spend limit, any org guardrail or workspace budgets on it, and the daily cap on `:free` models once you use them, each with its reset (00:00 utc: daily, monday, or the 1st). a management key also shows your account credits. the key is saved to `~/Library/Application Support/Submaxxing Bar/openrouter-key`, readable only by you. `OPENROUTER_API_KEY` overrides it.

## verify

github actions builds and attests every release. if the github cli is installed and logged in, the installer checks the attestation. to check by hand:

```sh
gh attestation verify SubmaxxingBar.zip --repo jakesciotto/submaxxing-bar
```

## john pork

sorry i made the macos icon for submaxxing bar this picture and i don't know how to change it (i do but i won't)

<img width="353" height="350" alt="image" src="https://github.com/user-attachments/assets/e2d496f2-87d4-46ed-8d47-ea6cd3459ca6" />

