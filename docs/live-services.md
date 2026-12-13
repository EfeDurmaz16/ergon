# Live GitHub read

Run from the package root on macOS with network access.

```sh
ERGON_LIVE_GITHUB=1 swift test --filter LiveServiceTests
```

The test is skipped unless the flag is exactly `1`. It checks that
`ErgonToolkit.gitHub()` offers `searchRepositories` as a read. It loads the
same bundled descriptor with an isolated transport, then calls the tool
through `Ergon.invokeTool`. The only allowed request is an anonymous GET
to GitHub's repository search for `repo:swiftlang/swift`. Cookies, credential
storage, response caching and redirects are disabled.

A pass requires HTTP 200, the projected repository name and stars label, and
one `autoRead` receipt. The test uses a temporary receipt directory and
removes it on exit. GitHub can see the public query and source IP. Network
failures and rate limits fail an opted-in run. No token, model, device or
Siri session is needed. This check covers only the public GitHub read path.
