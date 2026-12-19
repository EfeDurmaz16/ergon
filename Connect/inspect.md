# Find candidate functions

Use the installed CLI from a trusted project. Choose a small directory that contains the application logic. Omit the directory to scan the working directory.

```sh
ergon-connect inspect ./Sources
```

For a file named `Words.swift` starting with `func countWords(text: String) -> Int { … }`, the command prints a JSON array.

```json
[
  { "file": "Words.swift", "line": 1, "language": "swift", "name": "countWords", "parameters": ["text"] }
]
```

Open the file at the reported line. Review parameter types, return values, access checks and side effects before choosing any action. A function name cannot establish that an operation is safe to call. Inspection imports no project code, creates no files and grants no permissions. Results contain relative paths and identifiers, which may still be private.

- **Swift** recognizes top-level functions with up to two required `String`, `Bool`, `Int` or `Double` inputs and a scalar return of one of those types. Parameter names use the internal Swift names.
- **JavaScript and TypeScript** recognize named `export function` and `export async function` declarations with up to eight plain parameters. TypeScript parameters need a `string`, `number` or `boolean` annotation. JavaScript types require manual review.
- **Coverage** is approximate. This local scanner matches declarations at the start of a line with a parameter list of up to 512 characters. It skips ordinary comments and strings. Conditional builds, regular expressions and nested string interpolation may confuse it. It does not resolve types, overloaded names, methods, arrow functions or re-exports.

## Scan limits

Use a stable local checkout. The scanner looks at `.swift`, `.js`, `.mjs`, `.ts` and `.mts` files up to 128 KiB. It skips dot entries, symbolic links inside the directory, multiply linked files, common dependency and build directories and likely credential filenames. Filename filters are best effort. Git ignore rules are not evaluated.

A scan with more than 8,192 directory entries, 512 eligible files, 16 nested directory levels or 1,024 candidates fails. Choose a smaller subtree and retry. An empty array means no matching declaration was found within this subset.

See [Swift registration](../docs/swift-actions.md) and [provider setup](README.md#offer-an-action) for the next step.
