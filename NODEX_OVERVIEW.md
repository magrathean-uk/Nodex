# Nodex Project Overview

**Date:** December 25, 2025
**Status:** Active Development (Refactored)

## 1. Project State
Nodex is an agentless Linux server monitoring tool for iOS. It connects via SSH to provide real-time metrics and management capabilities.

**Recent Major Changes:**
- **Terminal Extraction:** The interactive SSH terminal feature has been removed from this app and extracted to a separate codebase (`~/app/Termex`).
- **Distro Standardization:** "CentOS" support has been deprecated and mapped to "RHEL". The app now unifies Red Hat-based distributions under the RHEL banner.
- **Design System Consolidation:** All shared UI components (backgrounds, cards, typography) have been consolidated into `UIHelpers.swift` to ensure consistency and fix project file references.

## 2. File Directory & Responsibilities
Below is a breakdown of the source files in `Nodex/`:

### Core & Application Lifecycle
- **`NodexApp.swift`**: The application entry point. Sets up the main window group.
- **`RootTabView.swift`**: The primary navigation controller. Manages the tab bar, theme application (forced Dark Mode), and high-level navigation between features.
- **`AppViewModel.swift`**: The central state manager. Handles SSH connection lifecycle, data polling loops (fast/slow intervals), capability detection, and publishes state changes to the UI.
- **`Models.swift`**: Defines core data structures (`HostConfig`, `SystemSnapshot`, `DockerContainer`, etc.). Includes the custom decoding logic for `DistroFamily` migration (CentOS -> RHEL).

### Feature Views
- **`OverviewView.swift`**: The main dashboard. Displays summary tiles for CPU, Memory, and Disk usage using a grid layout.
- **`OverviewDetails.swift`**: Detailed breakdown views for specific metrics (e.g., per-core CPU usage, detailed disk list).
- **`NetworkView.swift`**: Lists network interfaces with real-time RX/TX rates and sparkline charts.
- **`ServicesView.swift`**: Management interface for `systemd` services. Allows filtering and performing actions (Start/Stop/Restart).
- **`DockerView.swift`**: Docker management interface. Lists containers and images, showing status and allowing basic container lifecycle control.
- **`AlertsView.swift`**: Displays system alerts (threshold breaches) and raw log entries fetched via `journalctl`.
- **`SettingsView.swift`**: App-wide configuration and server management (Edit/Delete servers).
- **`OnboardingView.swift`**: The flow for adding new servers. Handles SSH credential input, connection testing, and OS detection.
- **`ChartsView.swift`**: Contains reusable SwiftUI charting components (`LineChart`, `Sparkline`) used across the app.

### Networking & Logic
- **`RealSSHExecutor.swift`**: The concrete implementation of the SSH client using `SwiftNIO` and `NIOSSH`. Manages the connection pool, authentication (Keys/Passwords), and command execution.
- **`SSHAbstractions.swift`**: Defines the `SSHExecuting` protocol and `SSHError` types to decouple the UI from specific SSH implementations.
- **`SSHCommands.swift`**: A collection of raw shell commands (e.g., `cat /proc/stat`, `docker ps`) sent to the remote host.
- **`Parsers.swift`**: Pure functions that transform raw string output from shell commands into strongly-typed Swift models.
- **`Formatters.swift`**: Utilities for formatting byte counts (e.g., "1.2 GB"), time intervals, and percentages.

### UI System
- **`UIHelpers.swift`**: The consolidated Design System. Contains:
    - **`AppBackground`**: Standard gradient background.
    - **`GlassCard`**: The primary container style for content.
    - **`MetricTile`**: Reusable component for dashboard metrics.
    - **`AppTypography`**: Standardized font styles.
    - **`Color` Extensions**: Semantic colors (`semanticGreen`, `semanticRed`, etc.).
- **`NotificationManager.swift`**: Manages local push notifications for system alerts (e.g., High CPU, Server Down).

### Data & Persistence
- **`MetricsStore.swift`**: (Internal) Helpers for managing historical metric data points.
- **`Stores.swift`**: (Internal) Persistence layers for miscellaneous app data.

### Legacy / Placeholders
- **`TerminalView.swift`**: Empty placeholder file. Retained to ensure the Xcode project file (`project.pbxproj`) remains valid without complex manual editing.
- **`TerminalSession.swift`**: Empty placeholder file. Retained for project consistency.

## 3. Extracted Functionality (Termex)
The interactive terminal code has been moved to:
`~/app/Termex/`

This directory contains:
- A copy of the original `TerminalView.swift` and `TerminalSession.swift`.
- Copies of `RealSSHExecutor`, `Models`, and `UIHelpers` to support standalone development.