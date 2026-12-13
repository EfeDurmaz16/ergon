import React, { useEffect, useState } from "react"
import { Alert, AppState, Text } from "react-native"
import { ErgonProvider, type Arguments } from "../../src/sdk.ts"
import { bookTools, createBooks, titles } from "../../src/books.ts"
import { Action, Screen, styles, type Session } from "./Screen"

function approve(caller: string, name: string, args: Arguments): Promise<boolean> {
  if (caller !== "assistant" || AppState.currentState !== "active" || name !== "bookmarkBook"
    || typeof args.title !== "string" || !titles.includes(args.title)) {
    return Promise.resolve(false)
  }
  const deadline = Date.now() + 30000
  return new Promise(resolve => {
    Alert.alert("Add bookmark?", `${caller} wants to save “${args.title}” in Books.`, [
      { text: "Deny", style: "cancel", onPress: () => resolve(false) },
      { text: "Approve", onPress: () => resolve(AppState.currentState === "active" && Date.now() < deadline) },
    ])
  })
}

export function Books({url, token}: Session) {
  const [shelf] = useState(createBooks)
  const [saved, setSaved] = useState<string[]>([])
  const [status, setStatus] = useState("Connecting")
  const [attempt, retry] = useState(0)
  useEffect(() => {
    let active = true
    async function serve() {
      setStatus("Connecting")
      const provider = new ErgonProvider({
        url, token, appId: "books", tools: bookTools, approve,
        async run(name, args) {
          if (!active || AppState.currentState !== "active") throw new Error("Inactive")
          const value = await shelf.run(name, args)
          if (name === "bookmarkBook") setSaved([...shelf.bookmarks])
          return value
        },
      })
      await provider.register()
      if (active) setStatus("Available to Assistant")
      while (active) {
        if (AppState.currentState === "active") await provider.poll()
        await new Promise<void>(resolve => setTimeout(resolve, 250))
      }
    }
    serve().catch(() => { if (active) setStatus("Disconnected") })
    return () => { active = false }
  }, [url, token, attempt, shelf])

  return <Screen title="Books">
    <Text style={styles.text}>{status}</Text>
    <Text style={styles.hint}>Keep Books open to answer searches and review bookmarks.</Text>
    {status === "Disconnected" && <Action label="Reconnect" press={() => retry(n => n + 1)} />}
    <Text style={styles.label}>AVAILABLE TITLES</Text>
    {titles.map(title => <Text key={title} style={styles.text}>{title}</Text>)}
    <Text style={styles.label}>BOOKMARKS</Text>
    <Text testID="savedTitles" style={styles.text}>{saved.join("\n") || "No bookmarks yet"}</Text>
  </Screen>
}
