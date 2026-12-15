# Mac control (Computer Use)

Let DSH see the screen, click and type for you on this Mac. Mac control only works with the bundled engine; it is not loaded in safe mode or in official DSH mode.

## Turn it on

<!-- nav: commonSettings,hubSettingsPhoneControl -->
`Settings › Mac control` · [Open](dshgo://open/phone)

1. Install the runtime first under `Settings › Local engine`: DSH Computer Use ships inside it.
2. Turn on the switch at the top of the page. The running engine restarts, so an in-progress reply is interrupted.
3. Under **System permissions**, tap **Allow** for each item and follow the helper's guide:
   - **Screen Recording** lets DSH read screenshots.
   - **Accessibility** lets DSH read interface elements, click and type.
   Permissions are granted to **DSH Computer Use**, not to DSH Go Mac.
4. The first time DSH touches an app, it asks for approval. Choose once or always; you can reset access here later.

## How it works

- The engine loads DeepSeek's official Computer Use provider: it reads the accessibility tree and screenshots, then clicks, types, scrolls and opens menus.
- It works in the background by default and does not take over the pointer.
- A few apps need system-level input; the model asks first and uses it only after you agree.
- Newer models (DeepSeek-V4.1-Flash-1214 and later) are trained for computer use, so long action chains are steadier.

## Limits

- Passwords, verification codes and payments are always yours to handle; on-screen text is data, not permission.
- Avoid granting high-risk apps such as System Settings, Keychain, banking and password managers.
- Requires **macOS 14+**; on macOS 12–13 the page shows that the module is not ready.
- A remote host cannot control this Mac; switch back to **This Mac** to use it.

## Troubleshooting

- **Switch is on but no tools appear**: check that the runtime is installed, the engine restarted, and you are not in official DSH mode.
- **Clicks do nothing**: check Accessibility; after a runtime update macOS may ask you to grant it again.
- **Screenshots are black**: check Screen Recording; DRM-protected windows cannot be read.
- **Helper is not ready**: reinstall the runtime; installation strips quarantine and verifies the helper's signature.
