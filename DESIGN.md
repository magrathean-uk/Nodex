---
version: alpha
name: Nodex
description: Dark server-monitoring UI with inky blue gradients, rounded cards, and monospaced metrics over calm glass surfaces.
colors:
  background: "#050A16"
  background-alt: "#08101F"
  surface: "#121926"
  surface-alt: "#182131"
  primary: "#007AFF"
  secondary: "#34C759"
  tertiary: "#FF9500"
  text: "#F5F7FB"
  text-muted: "#A7B3C7"
  success: "#34C759"
  warning: "#FF9500"
  danger: "#FF3B30"
typography:
  display-lg:
    fontFamily: "SF Pro Rounded, SF Pro Display, system-ui, sans-serif"
    fontSize: "34px"
    fontWeight: 700
    lineHeight: "40px"
    letterSpacing: "-0.02em"
  headline-md:
    fontFamily: "SF Pro Rounded, SF Pro Display, system-ui, sans-serif"
    fontSize: "22px"
    fontWeight: 700
    lineHeight: "28px"
    letterSpacing: "0em"
  body-md:
    fontFamily: "SF Pro Text, system-ui, sans-serif"
    fontSize: "15px"
    fontWeight: 500
    lineHeight: "22px"
    letterSpacing: "0em"
  label-sm:
    fontFamily: "SF Pro Text, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: "16px"
    letterSpacing: "0.03em"
  mono-sm:
    fontFamily: "SF Mono, ui-monospace, monospace"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: "16px"
    letterSpacing: "0em"
rounded:
  sm: "12px"
  md: "14px"
  lg: "16px"
  xl: "24px"
  full: "999px"
spacing:
  xs: "6px"
  sm: "10px"
  md: "14px"
  lg: "18px"
  xl: "24px"
  xxl: "32px"
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "#041019"
    typography: "{typography.body-md}"
    rounded: "{rounded.md}"
    padding: "{spacing.lg}"
    height: "48px"
  card:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.text}"
    typography: "{typography.body-md}"
    rounded: "{rounded.lg}"
    padding: "{spacing.lg}"
  status-pill:
    backgroundColor: "{colors.surface-alt}"
    textColor: "{colors.secondary}"
    typography: "{typography.label-sm}"
    rounded: "{rounded.full}"
    padding: "{spacing.sm}"
  metric-row:
    backgroundColor: "{colors.surface-alt}"
    textColor: "{colors.text}"
    typography: "{typography.mono-sm}"
    rounded: "{rounded.md}"
    padding: "{spacing.md}"
---

## Overview
Nodex should feel like a premium dark monitoring tool for live server health. It is calm, dense enough for real operational use, and visually anchored by rounded glass panels over a deep blue-black backdrop.

## Colors
Base layers stay inky and cold. Blue is the action color, green marks healthy state, amber marks caution, and red marks operational risk. Text should stay bright and sharply legible.

## Typography
Rounded system headlines give the shell a polished mobile feel. Body text is compact but readable. Metrics, timestamps, and technical values should use monospaced figures.

## Layout
Use centered cards, medium padding, and readable section spacing. Metrics and actions should cluster around the server they affect instead of being scattered across the screen.

## Elevation & Depth
Depth should come from gradient background separation, glass-like card layers, and soft glow, not heavy shadow stacks. Higher-priority cards can feel slightly brighter rather than physically lifted.

## Shapes
Cards and controls use medium to large radii. Pills and segmented controls should be fully rounded only when they represent compact state or scope changes.

## Components
Main pieces are hero metrics, server status cards, action rows, state pills, and technical detail rows with monospaced values.

## Do's and Don'ts
- Do keep health state and action state tightly coupled.
- Do use monospaced treatment for machine-like values.
- Don't introduce flat gray enterprise panels that kill the dark identity.
- Don't overload the shell with more than one accent per local task.
