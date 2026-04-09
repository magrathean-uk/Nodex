# Nodex Paywall Teslatlas-Style Redesign

## Goal

Make Nodex's payment page use the same overall structure and visual system as Teslatlas's paywall.

This is a UI restructure, not a billing logic rewrite.

## Chosen Approach

Use a full Teslatlas-style paywall structure in Nodex.

That means:

- top hero card
- separate subscription/pricing card
- separate included-features card
- separate billing/support card
- bottom safe-area action bar with primary CTA and secondary actions

Nodex keeps its own copy, text, URLs, and subscription actions, but the page layout, spacing rhythm, card breakdown, and button hierarchy should match Teslatlas.

## Why This Approach

- lowest design risk
- proven layout already exists in portfolio
- better iPhone and iPad structure
- removes the current "one long blob" feeling
- easier to maintain because sections are clearer

## Screen Structure

### Main scroll content

The page becomes a `ZStack` with:

- background gradient/material layer
- scroll view for content
- bottom safe-area inset action bar

The scroll content uses one centered column with Teslatlas-style top/bottom padding.

Order:

1. hero card
2. subscription card
3. included/features card
4. billing/support card

### Hero card

Contains:

- app icon
- title
- short value statement
- optional free-trial pill

This should read like a product intro, not pricing.

### Subscription card

Contains:

- section title
- storefront-driven price/trial text
- short pricing explainer
- retry button if StoreKit loading fails

This card handles price state cleanly:

- loading
- loaded
- App Store load failure

### Included/features card

Contains:

- section title
- 4-6 feature rows
- icon + text row styling matching Teslatlas hierarchy

### Billing/support card

Contains:

- section title
- short Apple billing explanation
- terms and privacy links
- inline error message area

## Bottom Action Bar

Use Teslatlas-style sticky bottom action area.

Contains:

- primary subscribe button
- secondary restore button
- secondary extra action
- short helper text under buttons

For Nodex, the extra secondary action should be:

- `Enter Demo Mode` when demo callback exists
- otherwise `Manage Subscription`

If space is tight on iPhone, secondary actions may stack instead of forcing a cramped horizontal row.

## Visual Rules

- use Teslatlas card breakdown and spacing rhythm
- use glass cards, not flat blocks
- use design-system spacing tokens where available
- keep content column narrow on iPad
- keep primary CTA visually detached from legal/support content
- preserve Nodex branding text and app purpose

## Data Flow

No subscription logic changes required.

Existing Nodex behavior stays:

- bootstrap/load product
- purchase
- restore
- subscribed callback
- dev/demo callback
- error handling

Only view composition changes.

## Error Handling

- StoreKit load failure stays visible in subscription card
- purchase/restore errors stay visible in support card
- disabled primary button when product is unavailable or loading

## Testing

Verify:

- iPhone layout
- iPad 13 layout
- loading price state
- loaded price state
- failed price load state
- subscribe button loading state
- restore button
- demo-mode button presence/absence
- links still open

## Scope Guard

Out of scope:

- changing subscription products
- changing store logic
- changing onboarding gating logic
- redesigning other screens
