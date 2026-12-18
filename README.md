# submaxxing bar

menu bar meters for your claude, codex, cursor, antigravity and openrouter limits. if your pace runs out before a limit resets, the meter says when (not cursor yet).

```sh
curl -fsSL https://raw.githubusercontent.com/jakesciotto/submaxxing-bar/main/install.sh | bash
```

## cursor

cursor encrypts its sign-in token. the app waits for you to click refresh, then macOS asks about "Cursor Safe Storage".

- allow: one prompt each time the app launches. pick this one.
- always allow: no more prompts, but any process you run can then read cursor's key, and every secret cursor stores, through `security`.
- deny: no more prompts until you click refresh.

the popover splits your cursor use by model, as a share of cost over 7 days and over the billing cycle. it reads the usage events behind cursor's dashboard. cursor doesn't document them, so a cursor update can hide the split until the app catches up. the meters still work. requests on auto show as auto, because cursor doesn't say which model it picked.

## openrouter

paste an api key into settings. the bar shows the key's spend limit, any org guardrail or workspace budgets on it, and the daily cap on `:free` models once you use them, each with its reset (00:00 utc: daily, monday, or the 1st). a management key also shows your account credits. the key goes in your login keychain as "Submaxxing Bar", never in a file. 0.1.9 and older kept it in `~/Library/Application Support/Submaxxing Bar/openrouter-key`; the app moves it to the keychain and deletes that file. `OPENROUTER_API_KEY` overrides it.

## antigravity

the popover splits your agy cli use by model, over 5 hours and 7 days. it reads the conversations agy keeps in `~/.gemini/antigravity-cli/conversations`. it counts the agy cli only, not the antigravity app. agy doesn't document that format, so an agy update can hide the split until the app catches up. the meters still work.

## updates

the app checks github for a new release at launch and every 6 hours. when one is out, the popover says so and gives you an update now button. the app downloads the release, checks its sha-256 against the one github lists, checks the build attestation if the github cli is installed and logged in, then swaps itself out and restarts. if a check fails, nothing changes. 0.1.9 and older can't do this, so run the install command one more time.

## icons

the sub icons come from [simple icons](https://simpleicons.org) (cc0). the logos belong to their companies. antigravity has no icon there, so it borrows gemini's.

## verify

github actions builds and attests every release. if the github cli is installed and logged in, the installer checks the attestation. to check by hand:

```sh
gh attestation verify SubmaxxingBar.zip --repo jakesciotto/submaxxing-bar
```

## john pork

sorry i made the macos icon for submaxxing bar this picture and i don't know how to change it (i do but i won't)

<img width="353" height="350" alt="image" src="https://github.com/user-attachments/assets/e2d496f2-87d4-46ed-8d47-ea6cd3459ca6" />

