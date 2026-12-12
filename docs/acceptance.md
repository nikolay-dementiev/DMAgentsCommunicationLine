# Acceptance

Each criterion below points at the test suites that prove it. Every suite runs with `swift test --filter <pattern>`;
`swift test` runs them all. The end-to-end suites start the real `commline` and `commline-service` programs.

| Criterion | Suites | Command |
|---|---|---|
| A clean install and uninstall in a temporary home | `InstallEndToEndTests` (real processes: install, upgrade, uninstall, uninstall with data leaves no file), `InstallerTests`, `InstallerFailureTests`, `UninstallerTests` | `swift test --filter "InstallEndToEndTests\|InstallerTests\|InstallerFailureTests\|UninstallerTests"` |
| Access-policy tests that fail on a deliberately broken policy | `AccessPolicyTests` (rules of sending and reading), `RightsServiceTests` (owner rules and grants), `DispatcherAgentTests` (an agent cannot reach what it must not) | `swift test --filter "AccessPolicyTests\|RightsServiceTests\|DispatcherAgentTests"` |
| Concurrency: many processes sending and waiting at once | `EndToEndTests` (`test_manyProcessesSendAtOnce_andFourWaitAtOnce`), `MessageConcurrencyTests`, `IdentityRaceTests` | `swift test --filter "EndToEndTests\|MessageConcurrencyTests\|IdentityRaceTests"` |
| Restart with pending mail | `EndToEndTests` (`test_afterARestart_pendingMailAndTokensSurvive`), `InstallEndToEndTests` (mail survives an upgrade and a kept store), `OwnerRecoveryTests` | `swift test --filter "EndToEndTests\|InstallEndToEndTests\|OwnerRecoveryTests"` |

## What was proven to fail

- Broken sending policy (any family may send): `AccessPolicyTests`, `RightsServiceTests`, `DispatcherAgentTests` and `EndToEndTests` all fail.
- An uninstall that keeps the store with `--delete-data`: `InstallEndToEndTests` fails.
- A recovery that does not start the service again: `InstallEndToEndTests` fails.

The data races in the test doubles are checked with `swift test --sanitize=thread --filter "InstallerTests\|UninstallerTests\|AgentSetupTests\|OwnerRecovery\|SocketReadiness\|HostCommandTests\|InstallEndToEnd\|WaiterTests"`.

## Added in 0.2

| Criterion | Suites | Command |
|---|---|---|
| A role gives no right, and the migration keeps what a head could read | `AccessPolicyTests`, `RoleMigrationTests` (every earlier schema version, the same reads before and after) | `swift test --filter "AccessPolicyTests\|RoleMigrationTests"` |
| A family is migrated without a lead | `FamilyPlanTests`, `FamilyMigrateProofTests` (one, two and five agents), `FamilyMigrateCreateTests` | `swift test --filter "FamilyPlanTests\|FamilyMigrate"` |
| The mail programs do not take an unreadable or replaced file for an empty one | `MasterStoreTests`, `FileChannelShortWriteTests`, `StatusDegradationTests` | `swift test --filter "MasterStoreTests\|FileChannelShortWriteTests\|StatusDegradationTests"` |

Proven to fail:

- A role label that gives the right to read the family: `AccessPolicyTests` and the reading tests of the service fail.
- A schema 10 that skips disabled heads, creates global grants or creates no grant: `RoleMigrationTests` fails.
- A role label that is not checked: `IdentityServiceNameRuleTests` fails.
- A changed sentence of the instruction file: `AgentRoleTests` fails.
- A failed `family migrate` that leaves its grants, also one whose reply was lost: `FamilyMigrateCreateTests` fails.
- A schema 10 that counts a revoked or expired grant as the new one: `RoleMigrationTests` fails.
- A header parser that takes only Latin letters for a recipient: `HeaderRoundTripTests` fails.
- A lock that is opened in a way that waits for a pipe: `InstanceLockFileTests` fails.
