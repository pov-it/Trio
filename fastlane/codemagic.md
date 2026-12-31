# Building Trio with Codemagic

Backup for when GitHub has no Mac available. It uses the same fastlane lanes, certificates and TestFlight app as "4. Build Trio". The configuration is in `codemagic.yaml`.

A personal account gets 250 free Mac minutes per month. Do not enable billing if you want to stay within that.

## Set up once

1. Sign in at https://codemagic.io/signup with GitHub and stay on the personal account. Teams get no free minutes.
2. Choose **Add application**, then GitHub. Give the Codemagic app access to **only** the `Trio` repository.
3. Create a [fine-grained GitHub token](https://github.com/settings/personal-access-tokens/new). Resource owner: the owner of this fork. Repository access: only `Match-Secrets`. Permission: **Contents, read-only**. Do not reuse the token from the GitHub secrets, because that one can change all your repositories.
4. In the Codemagic app settings, open **Environment variables**. Add these to a group called `trio` and mark each one as **Secret**:

| Name | Value |
|---|---|
| `TEAMID` | Same as the GitHub secret |
| `FASTLANE_KEY_ID` | Same as the GitHub secret |
| `FASTLANE_ISSUER_ID` | Same as the GitHub secret |
| `FASTLANE_KEY` | Same as the GitHub secret: the whole `.p8` file, including the BEGIN and END lines |
| `MATCH_PASSWORD` | Same as the GitHub secret `CODEMAGIC_MATCH_PASSWORD`, see below |
| `GH_PAT` | The new token from step 3 |

GitHub does not show saved secrets, so take the values from your own notes. If the `.p8` file is gone, make a new key with the role App Manager in App Store Connect, under **Users and Access**, **Integrations**.

## Certificates

Codemagic reads a copy of the certificates from the `codemagic` branch of `Match-Secrets`. That copy has its own password, so the original `MATCH_PASSWORD` is not needed.

1. Save a password of at least 20 characters as the GitHub secret `CODEMAGIC_MATCH_PASSWORD`, and as `MATCH_PASSWORD` in Codemagic.
2. Run "3. Create Certificates" on GitHub with **Only copy the certificates for Codemagic**. It takes about a minute and needs no Mac.

Repeat step 2 when the certificate or a profile has been renewed. To change the password, repeat both steps.

## Build

1. To save Mac minutes, first run "4. Build Trio" on GitHub with **Only run the checks that do not need a Mac**.
2. Make sure no build is waiting or running on GitHub. Two builds at once get the same build number and one upload fails.
3. In Codemagic choose **Start new build**, pick the branch and the workflow **Trio to TestFlight**.

Codemagic can only read the certificates. If they have expired or a profile is missing, run "3. Create Certificates" on GitHub first, and then once more with the copy option.
