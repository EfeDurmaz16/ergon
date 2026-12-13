# Call a connected app from Apple's local model

This Mac example asks the on-device model to find a book using an independently running provider. It requires macOS 26 or later, Xcode with Swift 6.1 or later, and a ready Apple Intelligence model.

1. Start the [gateway](../../README.md) with a separate `ERGON_READER_TOKEN` and start the read-only Books provider with `node --experimental-strip-types src/books-host.ts` from `Connect`. The [Swift provider](../swift/README.md) is another option. Use one provider at a time.
2. In a separate client shell, set only `ERGON_CLIENT_TOKEN` to the gateway's reader token. Set `ERGON_URL` if the gateway runs on a different loopback port. The default is `http://127.0.0.1:4783`.
3. From `Connect`, run the check.

```sh
examples/assistant/check.sh
```

The script compiles the current Ergon sources and the assistant in a temporary directory. Expect `On-device model verified books.searchBooks through the gateway. Swift by Example` on success.

[Assistant.swift](Assistant.swift) looks up the exact read and argument schema, supplies its own tool description and registers one typed closure with `Ergon.localWorkflow`. The demo accepts only the synthetic query `Swift` and the expected book. The gateway checks the read effect again at dispatch. The check requires one successful read receipt and fails if the model is unavailable or skips the tool. The script uses no remote model. It checks tool execution, not the wording of the model's reply.

Use synthetic data. The local receipt includes arguments and results in plaintext. The program attempts to remove it on exit.
