# A ten-app pilot

The proposed goal is ten independently maintained applications. This repo ships zero pilot records. The test spins up ten synthetic providers with the same tool name and checks isolation on loopback. Passing it gives no evidence of external adoption.

## Collect only with permission

Ask each maintainer if they want to contribute the fields below to a local, aggregate evaluation. Explain who will see it, the purpose and the deletion date first. Skip nonparticipants entirely. Include unsuccessful attempts from volunteers. A valid activation requires a separate client to discover and successfully call the app's own handler. Verify the result in the app. A bundled demo, CI run, clone or dependency install cannot qualify.

Keep one snapshot per app outside the repository in a private JSON array. Assign a random 16-byte hex code per app for this pilot only. A maintainer can keep their code to request removal. Avoid storing names, contact details, repository links, account IDs, prompts, results, credentials or precise timestamps. Delete withdrawn records and regenerate the report. Delete the file after the agreed window.

The following example is excluded from every pilot count.

```json
[
  {
    "app": "0123456789abcdef0123456789abcdef",
    "source": "fixture",
    "consent": true,
    "minutes": 4,
    "daysObserved": 14,
    "repeatDay": 8,
    "blocker": "deployment",
    "hostedTrial": true
  }
]
```

- Use `source: "independent"` only for a verified independent app. Independence and consent are operator attestations. The report cannot authenticate them.
- Round elapsed minutes up from the first setup attempt to the first verified call. Set `minutes` to null for an unsuccessful attempt, `daysObserved` to 0 and `repeatDay` to null.
- After activation, record completed days observed. Day 1 is the first 24 hours after activation. Record the first successful reuse during days 7 through 14 inclusive. Use null if none. Update the existing row in place.
- Ask for the main blocker before mentioning hosting. Choose `none`, `deployment`, `auth`, `operations` or `other`. Set `hostedTrial` to true only if the maintainer explicitly agrees to try a hosted endpoint. This does not authorize deployment or data transfer.

## Run locally

From `Connect`, use Node 22.23 or 24.19. The report reads stdin, prints counts only and makes no network requests. Empty input produces zero counts. Identical rows collapse. Conflicting snapshots fail. During withdrawal, a row containing only the same app code, source and `consent: false` suppresses that app even if an old snapshot remains in the input.

```sh
node --experimental-strip-types --test examples/adoption/*.test.ts
node --experimental-strip-types examples/adoption/report.ts < /path/to/private-pilot.json
```

Report activation and calls within five minutes over all consenting independent attempts. Report returns over apps observed for the full 14 days. A zero denominator means no estimate. Keep small-cohort totals private.

## Decide what to build

If setup or authentication blocks activation, improve the SDK and guides first. Look for repeated deployment or operations friction paired with willingness to try hosting in the same apps. That count is `willingWithHostingBlocker`. If it recurs, test a small opt-in managed pilot against self-hosting. Compare activation time, support effort and reuse. Expressed interest alone cannot establish willingness to pay or demand for an Ergon account.
