# FoodFinder upload to Google Drive

The meal library can upload meals with their original photos and videos to a folder in the user's own Google Drive. The files have the same names as in the export ZIP (`meals.json`, `meals.csv`, `items.csv`, `inputs.json`, `inputs/<meal id>/`, `photos/`), plus `research.json` when glucose and insulin are included.

## Setup for a build

The upload needs an OAuth client of the type iOS, because Google ties it to the bundle identifier.

1. Open [Google Auth Platform](https://console.cloud.google.com/auth/clients) in a Google Cloud project and enable the Google Drive API there.
2. Set up the sign-in page: audience External, and publish it under Audience. While it is in testing, Google ends every connection after seven days. The only scope is `drive.file`, which needs no review by Google.
3. Create a client of the type iOS with the bundle identifier `org.nightscout.<TEAMID>.trio`.
4. Put the client ID in `Config.xcconfig` as `GOOGLE_DRIVE_CLIENT_ID`. It is not a secret. There is no client secret; the sign-in uses PKCE.

## How it works

- `AIInsights_GoogleDrive.swift`: sign-in, tokens and the Drive requests. The refresh token is in the keychain of this phone only.
- `AIInsights_MealDriveSync.swift`: compares the phone with the folder and uploads what is missing. Photos and videos go first and the JSON and CSV files last, so those never name a file that is not there.
- `AIInsights_MealDriveUploader.swift`: settings and state. The automatic upload runs when the app is opened, at most every 15 minutes, and only over Wi-Fi.
- Every file carries its path as a private Drive property, so an interrupted upload continues where it stopped. A video that was removed from the phone for space stays in Drive.
- A new installation starts a new folder, so an empty app never replaces earlier data.
