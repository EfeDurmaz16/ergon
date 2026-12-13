import React from "react"
import { Pressable, ScrollView, StatusBar, StyleSheet, Text } from "react-native"

export type Session = { token: string, url: string }

export function Screen({ title, children }: React.PropsWithChildren<{ title: string }>) {
  return <ScrollView style={styles.screen} contentContainerStyle={styles.body}
    contentInsetAdjustmentBehavior="automatic" keyboardShouldPersistTaps="handled">
    <StatusBar barStyle="dark-content" />
    <Text style={styles.label}>ERGON  /  LOCAL SESSION</Text>
    <Text accessibilityRole="header" style={styles.title}>{title}</Text>
    {children}
  </ScrollView>
}

export function Action({ label, press, disabled }: {label: string, press(): void, disabled?: boolean}) {
  return <Pressable accessibilityRole="button" accessibilityState={{ disabled }} onPress={press}
    disabled={disabled} style={({pressed}) => [styles.button, disabled && styles.disabled, pressed && styles.pressed]}>
    <Text style={styles.action}>{label}</Text>
  </Pressable>
}

export const styles = StyleSheet.create({
  screen: { backgroundColor: "#FDFDFD" },
  body: { paddingHorizontal: 24, paddingVertical: 40, gap: 16 },
  title: { fontSize: 34, color: "#151515", fontWeight: "600", marginBottom: 16 },
  label: { fontSize: 13, letterSpacing: 1, fontWeight: "600", color: "#575757" },
  text: { fontSize: 18, color: "#151515" },
  hint: { fontSize: 16, color: "#575757" },
  input: { backgroundColor: "#F1F1F1", padding: 16, color: "#151515", fontSize: 18, borderRadius: 8 },
  button: { padding: 16, backgroundColor: "#1E56F0", borderRadius: 8 },
  disabled: { backgroundColor: "#575757" },
  pressed: { backgroundColor: "#151515" },
  action: { color: "white", fontWeight: "600", textAlign: "center", fontSize: 17 },
})
