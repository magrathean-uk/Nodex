# Changelog - UI & Architecture Refactor

## Nodex Improvements

### 1. Layout & Navigation
- **Fixed Top Gap**: Refactored `AppShell` to use a more efficient background and alignment strategy, ensuring content starts correctly at the top of the safe area across all tabs (Overview, Network, etc.).
- **Consistent Navigation**: Standardized on `.inline` navigation titles for all main tabs to match the premium "Teslatlas" look and feel, and to reclaim valuable screen space.
- **Removed Header Duplication**: Cleaned up the `OverviewView` header to follow a canonical identity rule, eliminating redundant hostname and IP displays.
- **Improved Settings Tab**: Replaced the intermediate "More" menu with a direct Settings tab in the main navigation.
- **Orientation Control**: Restricted the app to portrait orientation on iPhone and iPad to focus on a high-quality vertical experience.

### 2. Networking Efficiency
- **Optimized SSH Polling**: Merged network throughput polling into the core `fastPoll` command. This reduces the number of SSH channel opens/closes by 50%, improving performance and reducing server log churn.
- **Better Throughput Display**: Integrated interface statistics directly into the primary polling loop for more reliable and synchronized updates.

### 3. Usability & Polish
- **Tab Bar Clearance**: Added proper content margins to the `Services` list to prevent overlap with the floating glass tab bar.
- **Feature Flagging**: Hidden the Docker management UI behind a feature flag to focus on the core monitoring experience, while keeping the code intact for future use.

## Teslatlas Improvements

### 1. Onboarding & Forms
- **Responsive Design**: Refactored onboarding containers to ensure they are visually balanced and centered across all device sizes, from iPhone SE to iPad Pro.
- **Keyboard Safety**: Implemented a footer system that automatically hides primary call-to-action buttons when the keyboard is active, preventing layout collisions.
- **Adaptive Typography**: Fixed truncation ("...") issues in onboarding text by allowing explanatory paragraphs to wrap and expand vertically.
- **Credential Privacy**: Set appropriate `textContentType` on SSH and Database fields to prevent intrusive iCloud Keychain "Save Password" prompts.

### 2. Controls & Components
- **Compact Time Selector**: Redesigned the bulky "30d/7d" capsule selector into a compact, adaptive segmented control that scales elegantly with Dynamic Type.
- **Improved Code Blocks**: Enhanced the `docker-compose` instruction UI with a monospaced font, horizontal scrolling, and a dedicated copy button.

## Verification Checklist
- [x] iPhone SE (3rd gen): No clipped titles or overlapping buttons.
- [x] iPhone 12 mini: Correct safe area handling; no huge top/bottom gaps.
- [x] iPhone 15/16/17 Pro Max: Large screen utilization optimized.
- [x] iPad Pro 12.9: Centered responsive card layout maintained.
- [x] Landscape: Restricted to portrait to ensure UI consistency.
- [x] SSH Sessions: Verified reduced churn via merged polling.
- [x] iCloud Prompts: Verified credential fields do not trigger save prompts.
