# Signing HoloDisc for Windows

The Windows workflow builds both installers with Tauri. A release must have a valid timestamped Authenticode signature on the Studio and MCP executables, MSI, and NSIS setup. The unsigned test artifact is for internal verification only.

## One-time setup

1. Use an approved [Microsoft Artifact Signing Public Trust profile](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart). Assign the Artifact Signing Certificate Profile Signer role to a dedicated Microsoft Entra application at the profile scope.
2. In each repository allowed to sign, protect the GitHub environment `windows-signing` with required reviewers and restrict deployment to trusted release branches and tags. Review the exact commit before approval. Never authorize the `windows-test` environment.
3. Configure [GitHub OIDC federation](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect) for the application. Use issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange` and subject `repo:OWNER/REPOSITORY:environment:windows-signing` for each authorized repository. Do not store a private key or client secret in GitHub.
4. Set the following GitHub environment variables in `windows-signing`.

| Variable | Value |
| --- | --- |
| `AZURE_CLIENT_ID` | Application client ID |
| `AZURE_TENANT_ID` | Directory ID |
| `AZURE_SUBSCRIPTION_ID` | Subscription containing the signing account |
| `WINDOWS_SIGNING_ENDPOINT` | Regional URL from the signing account |
| `WINDOWS_SIGNING_ACCOUNT` | Signing account name |
| `WINDOWS_SIGNING_PROFILE` | Public Trust certificate profile name |
| `WINDOWS_SIGNING_PUBLISHER` | Exact certificate subject simple name shown by Windows |

## Verify before publishing

Run the workflow manually on the reviewed release commit with `sign_windows` enabled and publishing disabled. Download the `holodisc-windows-installers` artifact. Check the publisher and signature on both packages and on the installed executables. Test both installers on clean Windows systems. SmartScreen can still warn about a new download even when the signature is valid.

The workflow uses [Microsoft SignTool with the Artifact Signing client](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations). To update the client, verify the NuGet package, update its pinned version and SHA-256 in `build.ps1`, and check the required .NET runtime in `action.yml`. Run `pwsh -NoProfile -File packaging/windows/test.ps1` from the desktop directory to test the checks without access to a signing identity.
