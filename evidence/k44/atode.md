# K44: the real model with the 45 items of Atode

Date: 2026-12-28. Criterion: K44-AC19. Model: `claude-opus-5-6`. One try. Rules: [atode-board.json](atode-board.json).

**The result is not 45 of 45. It is 36 of 45.** All 15 sure values are right. Of the 30 values that are not sure, 21 are
right, 6 are different, and 3 have no value. No row that is not sure is selected at the start, so a click on "Change" does not
write one of these 9 without the owner.

## How

A script outside the repository read the open items and 14 items that were closed in the meantime, with their titles and
texts. It used the saved labels, took out the milestones, and called the real `Koba.Upkeep.Proposal` and
`Koba.Upkeep.Chooser`. It did not load `Koba.Upkeep.Writer`, and nothing on GitHub changed. The `about` texts of the rules are
the descriptions of the milestones, word for word. They do not come from the 45 answers. I did not change the rules after
the result, because a rule that is made from the answers proves nothing.

## The 9 differences

| Items | What occurred |
|---|---|
| 149, 156 | Their author is not in `text_from`, so the model did not read them. This is correct for the rule |
| 171 | The model said that no milestone clearly fits, because the work is for four clients |
| 124, 127, 152 | The work is about a release. The model selected `Infra v1`, whose description names "the release workflow" |
| 153, 154 | The work is a test of one app. The model selected the app, and the owner selected `Tooling and setup` |
| 168 | It has two component labels. The model selected the extension, and the owner selected `Infra v1` |

The descriptions of `Infra v1` and `Tooling and setup` both name the release. A better `about` text for these two in the file
of Atode can help. Only the owner knows the correct border, and this must then be measured with new items.

## All 45 values

The reasons are texts of the model.

| Item | Kind | Owner | Koba | Same | Sure | Reason |
|---|---|---|---|---|---|---|
| 123 | issue | Chrome extension v1 | Chrome extension v1 | yes | not sure | No label leads to a milestone. The model: It changes the built Chrome extension so that the store review can see its permission use. |
| 124 | issue | Tooling and setup | Infra v1 | NO | not sure | No label leads to a milestone. The model: It changes the release dispatch and the release workflow to refuse a new macOS image early. |
| 127 | issue | Chrome extension v1 | Infra v1 | NO | not sure | No label leads to a milestone. The model: It adds a manual release workflow that publishes the extension to the Chrome Web Store. |
| 128 | issue | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It combines dependency updates for workflows and packages across the repository. |
| 131 | issue | Chrome extension v1 | Chrome extension v1 | yes | sure | The label component:extension leads only to this milestone |
| 132 | issue | Chrome extension v1 | Chrome extension v1 | yes | sure | The label component:extension leads only to this milestone |
| 133 | issue | Web app v1 | Web app v1 | yes | not sure | No label leads to a milestone. The model: It redesigns the home and navigation of the web app first, with other clients in later slices. |
| 134 | issue | Chrome extension v1 | Chrome extension v1 | yes | sure | The label component:extension leads only to this milestone |
| 135 | issue | Desktop app v1 | Desktop app v1 | yes | sure | The label component:desktop leads only to this milestone |
| 136 | issue | Mobile app v1 | Mobile app v1 | yes | sure | The label component:mobile leads only to this milestone |
| 137 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a GitHub action that installs the repository's development tools. |
| 138 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It is a routine update of a GitHub action used in the repository workflows. |
| 139 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a development dependency in the design tools folder. |
| 140 | pull | MCP server v1 | MCP server v1 | yes | not sure | No label leads to a milestone. The model: It updates the dart_mcp package, which the Dart MCP server is built on. |
| 141 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It defines the repository checks as mise tasks. |
| 142 | issue | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It makes an unstable test in a shared package steady on GitHub runners. |
| 143 | issue | Web app v1 | Web app v1 | yes | sure | The label component:web leads only to this milestone |
| 144 | issue | Chrome extension v1 | Chrome extension v1 | yes | sure | The label component:extension leads only to this milestone |
| 145 | issue | CLI v1 | CLI v1 | yes | sure | The label component:cli leads only to this milestone |
| 146 | issue | CLI v1 | CLI v1 | yes | sure | The label component:cli leads only to this milestone |
| 147 | issue | Web app v1 | Web app v1 | yes | not sure | No label leads to a milestone. The model: It adds an offline demo build of the web app. |
| 148 | issue | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It improves the static contributor and documentation site, which is not a released component. |
| 149 | issue | Tooling and setup | no value | NO | not sure | No label leads to a milestone. Its author is not in text_from, so the model did not read it |
| 150 | issue | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It fixes a test stall in a shared package that blocks the verify run. |
| 151 | issue | Desktop reader | Desktop reader | yes | not sure | No label leads to a milestone. The model: It fixes the keyboard focus and Escape behavior of the reader in the desktop app. |
| 152 | issue | Web app v1 | Infra v1 | NO | not sure | No label leads to a milestone. The model: It releases several components through the release workflow and records the evidence. |
| 153 | issue | Tooling and setup | Web app v1 | NO | not sure | No label leads to a milestone. The model: It fixes an unstable E2E scenario for the web app demo. |
| 154 | issue | Tooling and setup | Mobile app v1 | NO | not sure | No label leads to a milestone. The model: It fixes the mobile E2E script so that a Chrome prompt does not stop the run. |
| 155 | issue | Server v1 | Server v1 | yes | sure | The label component:server leads only to this milestone |
| 156 | issue | Tooling and setup | no value | NO | not sure | No label leads to a milestone. Its author is not in text_from, so the model did not read it |
| 157 | issue | Tooling and setup | Tooling and setup | yes | not sure | Its labels lead to Mobile app v1 and Desktop app v1 and Tooling and setup. The model: It selects and builds one release tool for the desktop, Android, and iOS apps. |
| 158 | issue | Desktop app v1 | Desktop app v1 | yes | sure | The label component:desktop leads only to this milestone |
| 159 | issue | Mobile app v1 | Mobile app v1 | yes | sure | The label component:mobile leads only to this milestone |
| 160 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a Ruby dependency of the fastlane release tooling. |
| 161 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a Ruby dependency of the fastlane release tooling, not a released component. |
| 162 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a Ruby dependency of the fastlane release tooling, not a released component. |
| 163 | pull | Server v1 | Server v1 | yes | not sure | No label leads to a milestone. The model: The Dart PostgreSQL driver is most likely used by the Serverpod server for its database. |
| 164 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a Ruby dependency of the fastlane release tooling, not a released component. |
| 165 | pull | Tooling and setup | Tooling and setup | yes | not sure | No label leads to a milestone. The model: It updates a Ruby dependency of the fastlane release tooling, not a released component. |
| 166 | issue | Tooling and setup | Tooling and setup | yes | sure | The label component:tooling leads only to this milestone |
| 167 | issue | Mobile app v1 | Mobile app v1 | yes | sure | The label component:mobile leads only to this milestone |
| 168 | issue | Infra v1 | Chrome extension v1 | NO | not sure | Its labels lead to Chrome extension v1 and Infra v1. The model: The bug is that sign-in from the Chrome Web Store build of the extension fails with a self-hosted server. |
| 169 | issue | Mobile app v1 | Mobile app v1 | yes | sure | The label component:mobile leads only to this milestone |
| 170 | issue | Chrome extension v1 | Chrome extension v1 | yes | not sure | No label leads to a milestone. The model: The video promotes the Chrome extension and is for its Chrome Web Store listing. |
| 171 | issue | Chrome extension v1 | no value | NO | not sure | Its labels lead to Chrome extension v1 and Mobile app v1 and Desktop app v1. The model does not know: The work covers the extension, macOS, iOS and Android equally, so no single milestone clearly fits. |
