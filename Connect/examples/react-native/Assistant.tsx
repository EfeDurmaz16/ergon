import React, { useState } from "react"
import { AccessibilityInfo, Keyboard, Text, TextInput } from "react-native"
import { ErgonClient } from "../../src/sdk.ts"
import { Action, Screen, styles, type Session } from "./Screen"

export function Assistant({url, token}: Session) {
  const [query, edit] = useState("Swift")
  const [busy, wait] = useState(false)
  const [result, setResult] = useState("Books will ask before saving a bookmark.")

  function show(message: string) {
    setResult(message)
    AccessibilityInfo.announceForAccessibility(message)
  }

  async function request() {
    Keyboard.dismiss()
    wait(true)
    show("Looking for Books…")
    try {
      const client = new ErgonClient({url, token})
      const tools = (await client.listTools()).filter(t => t.appId === "books")
      if (!tools.some(t => t.name === "searchBooks" && t.effect === "read")
        || !tools.some(t => t.name === "bookmarkBook" && t.effect === "approval")) {
        return show("Open Books and check your access.")
      }
      const title = await client.call("books.searchBooks", {query: query.trim()}, true)
      if (title === "No matching book.") return show(title)
      show(`Found “${title}”. Confirm the bookmark in Books within 30 seconds.`)
      show(await client.call("books.bookmarkBook", {title}))
    } catch (error) {
      show(error instanceof Error && error.message === "denied"
        ? "Bookmark declined" : "Could not confirm the result. Check Books before trying again.")
    } finally {
      wait(false)
    }
  }

  return <Screen title="Assistant">
    <Text style={styles.label}>TITLE KEYWORD</Text>
    <TextInput accessibilityLabel="Title keyword" style={styles.input} value={query} onChangeText={edit}
      editable={!busy} maxLength={80} returnKeyType="done" />
    <Action label={busy ? "Working…" : "Find and bookmark"} press={request} disabled={busy || !query.trim()} />
    <Text style={styles.text}>{result}</Text>
  </Screen>
}
