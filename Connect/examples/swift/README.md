# Swift Shelf provider

Expose the existing [Swift Shelf](../../../docs/shelf.md) example to a Connect client on a Mac with macOS 26 or later and a compatible Swift toolchain. From `Connect`, build the read-only executable and exercise the full path with an isolated loopback gateway.

```sh
swift build --package-path .. --product ErgonShelf
node --experimental-strip-types --test examples/swift/provider.test.ts
```

The test discovers only `books.searchBooks`, checks that bookmarking fails and searches for `Trees`. The Swift handler must return `A Guide to Urban Trees`.

To serve other clients, start the [gateway](../../README.md) separately. Supply its `ERGON_PROVIDER_TOKEN` to this process and set `ERGON_URL` if you changed the default loopback address. Use only one provider for `books` at a time.

```sh
node --experimental-strip-types examples/swift/provider.ts
```

The provider checks the compiled Shelf catalog against a fixed read before registration. Each query starts a fresh local process with an empty environment and sends one JSON message on stdin. [Shelf](../../../Sources/ErgonShelf/Shelf.swift) limits its own MCP server to search and calls through Ergon's execution checks. Use a trusted local build and synthetic inputs. The synchronous process launch suits this small, stateless read. Other tools and persistent sessions require separate review.
