# Return a scalar to an AI client

Declare the result on both the provider and gateway policy. This Connect read accepts two safe integers and returns a native boolean.

```ts
import { ErgonProvider, type Tool } from "ergon-connect"

const newer: Tool = {
  name: "isNewer", description: "Check whether the candidate build number is newer.",
  effect: "read", outputType: "boolean",
  inputSchema: {
    type: "object", additionalProperties: false, required: ["candidate", "current"],
    properties: { candidate: { type: "integer" }, current: { type: "integer" } },
  },
}

const host = new ErgonProvider({
  url, token: providerToken, appId: "builds", tools: [newer],
  async run(_, args) {
    if (typeof args.candidate !== "number" || typeof args.current !== "number") throw new Error("Invalid build")
    return args.candidate > args.current
  },
})
```

Use the [provider registration and polling loop](README.md#offer-an-action). A client with a grant for `builds.isNewer` can request a specific type. The final argument pins the call to reads.

```ts
const result: boolean = await client.callTyped("builds.isNewer", { candidate: 9, current: 10 }, "boolean", true)
```

The client checks discovery first. The gateway checks the expected result type again before dispatch. If a write returned an invalid value, verify its effect in the app before taking further action.

| Connect outputType | Swift read result | MCP structuredContent.value |
| --- | --- | --- |
| string or omitted | String | JSON string, up to 4096 UTF-8 bytes in Connect |
| boolean | Bool | JSON boolean |
| integer | Int | Safe integer between -9007199254740991 and 9007199254740991 |
| number | Double | Finite number |

Both [Swift](../docs/swift-actions.md) and Connect put the scalar schema under `outputSchema.properties.value`. MCP text remains available. For the call above, the text is `"false"` while the structured value is `false`. Use the structured result for branching. Connect currently supports only these scalar outputs.

The existing `client.call` returns text. Use an updated client and gateway for `callTyped`. See [wire compatibility](protocol.md#exchange) and [tests](tests/typed.test.ts).
