# Next release: use the magrathean.uk/solutions URLs

Release trigger (1 October 2026). Before or as part of the **next release** of
anything built from this repository, replace the former product-site URLs and
support addresses below. The former domains currently 301 to the new pages, but
those redirects end when the domains lapse (most expire in May 2027). Delete
this file once every reference is updated and released.

| Former | Current |
| --- | --- |
| `https://auditex.hu/<path>` | `https://magrathean.uk/solutions/auditex/<path>` |
| `https://codexex.eu/<path>` | `https://magrathean.uk/solutions/codexex/<path>` |
| `https://nodexapp.eu/<path>` | `https://magrathean.uk/solutions/nodex/<path>` |
| `https://termexapp.eu/<path>` | `https://magrathean.uk/solutions/termex/<path>` |
| `https://teslacam.eu/<path>` | `https://magrathean.uk/solutions/tescam/<path>` |
| `https://teslatlas.eu/<path>` | `https://magrathean.uk/solutions/teslatlas/<path>` (old `/privacy/` and `/terms/` → `/app/privacy/`, `/app/terms/`; donate → `https://magrathean.uk/donate/?product=teslatlas`) |
| `https://magrathean.uk/apps/<slug>/` | `https://magrathean.uk/solutions/<slug>/` |
| Product support e-mail | `contact+<slug>@magrathean.uk` (`auditex`, `codexex`, `nodex`, `termex`, `tescam`, `teslatlas`); `contact+teslacam@` becomes `contact+tescam@` |

Also update the App Store Connect marketing, support and privacy URLs for each
app. Historical records (release-key files, changelogs, archived plans) may keep
their original URLs when the value is part of the record.

## References found in this repository

- `.github/SECURITY.md:41` — `[Terms of Service](https://nodexapp.eu/terms/).`
- `.github/SUPPORT.md:3` — `The [Nodex website](https://nodexapp.eu/) lists [contact+nodex@magrathean.uk](mailto:contact+nodex@magrathean.uk) for app support. For licen`
- `LICENSE:18` — `(https://nodexapp.eu/terms/), not by this licence.`
- `Nodex/UI/Screens/Paywall/PaywallView.swift:21` — `private let termsURL = URL(string: "https://nodexapp.eu/terms/")!`
- `Nodex/UI/Screens/Paywall/PaywallView.swift:22` — `private let privacyURL = URL(string: "https://nodexapp.eu/privacy/")!`
- `Nodex/UI/Screens/Settings/SettingsLegalResetSection.swift:13` — `if let url = URL(string: "https://nodexapp.eu/privacy/") {`
- `Nodex/UI/Screens/Settings/SettingsLegalResetSection.swift:29` — `if let url = URL(string: "https://nodexapp.eu/terms/") {`
- `README.md:10` — `<a href="https://nodexapp.eu">Website</a> ·`
- `README.md:12` — `<a href="https://nodexapp.eu/privacy/">Privacy</a>`
- `README.md:95` — `[terms of use](https://nodexapp.eu/terms/) for the full conditions.`
- `docs/development/release.md:33` — `Validate the matching metadata directory with `asc metadata validate --dir marketing/app-store/<version>/metadata`, then preview the upload `
- `marketing/app-store/2.0/metadata/en-GB/description.txt:17` — `Privacy Policy: https://nodexapp.eu/privacy/`
- `marketing/app-store/2.0/metadata/en-GB/description.txt:18` — `Terms of Use (EULA): https://nodexapp.eu/terms/`
- `marketing/app-store/2.0/metadata/en-GB/marketing_url.txt:1` — `https://nodexapp.eu/`
- `marketing/app-store/2.0/metadata/en-GB/support_url.txt:1` — `https://nodexapp.eu/`
- `marketing/app-store/4.0.1/metadata/app-info/en-GB.json:4` — `"privacyPolicyUrl": "https://nodexapp.eu/privacy/"`
- `marketing/app-store/4.0.1/metadata/version/4.0.1/en-GB.json:2` — `"description": "Nodex is an SSH-first server monitoring app for Linux hosts.\n\nNo agent required. Connect directly over SSH and get the ope`
- `marketing/app-store/4.0.1/metadata/version/4.0.1/en-GB.json:4` — `"marketingUrl": "https://nodexapp.eu/",`
- `marketing/app-store/4.0.1/metadata/version/4.0.1/en-GB.json:5` — `"supportUrl": "https://nodexapp.eu/",`
- `marketing/app-store/4.0/metadata/app-info/en-GB.json:1` — `{"name":"Nodex","subtitle":"Linux monitor in pocket","privacyPolicyUrl":"https://nodexapp.eu/privacy/"}`
- `marketing/app-store/4.0/metadata/version/4.0/en-GB.json:1` — `{"description":"Nodex is an SSH-first server monitoring app for Linux hosts.\n\nNo agent required. Connect directly over SSH and get the ope`
- `marketing/app-store/5.0.0/metadata/app-info/en-GB.json:4` — `"privacyPolicyUrl": "https://nodexapp.eu/privacy/"`
- `marketing/app-store/5.0.0/metadata/version/5.0.0/en-GB.json:2` — `"description": "Nodex is an SSH-first server monitoring app for Linux hosts.\n\nNo agent required. Connect directly over SSH and get the ope`
- `marketing/app-store/5.0.0/metadata/version/5.0.0/en-GB.json:4` — `"marketingUrl": "https://nodexapp.eu/",`
- `marketing/app-store/5.0.0/metadata/version/5.0.0/en-GB.json:5` — `"supportUrl": "https://nodexapp.eu/",`
- `marketing/app-store/6.0.0/metadata/app-info/en-GB.json:4` — `"privacyPolicyUrl": "https://nodexapp.eu/privacy/"`
- `marketing/app-store/6.0.0/metadata/version/6.0.0/en-GB.json:2` — `"description": "Nodex is an SSH-first server monitoring app for Linux hosts.\n\nNo agent required. Connect directly over SSH and get the ope`
- `marketing/app-store/6.0.0/metadata/version/6.0.0/en-GB.json:4` — `"marketingUrl": "https://nodexapp.eu/",`
- `marketing/app-store/6.0.0/metadata/version/6.0.0/en-GB.json:5` — `"supportUrl": "https://nodexapp.eu/",`
