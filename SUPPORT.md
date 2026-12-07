# Liso App Support

<!-- app-support-revision: 2026-12-07 -->
## Ask Liso Help

In Liso 2.2, open **Settings → Contact Support → Ask Liso Help**. On Welcome, Unlock, and setup screens, use the **?** button. The assistant uses Liso's public help material. When you tap Send, the question and basic app context go to the help service. Vault contents and diagnostic reports are excluded. Keep passwords, recovery phrases, and keys out of chat. Email Support remains available, and you can choose to include your question in the email draft. If your vault is unlocked, you can also review a redacted diagnostic report and include it in the email.

## Smart Cleanup

Open **Smart Cleanup** in the Vault menu or command palette. Auto-organize suggests folders and tags for recognized login domains. Duplicate cleanup combines compatible records and moves the extras to Trash. Review records with conflicts individually. Vault hygiene lists items that may need attention. Select the proposed changes you want to apply. Undo is available on the result screen while the vault stays unlocked. Liso skips records that changed after the review was prepared.

## Guided password rotation

From **Password Health**, start **Guided password rotation** or open it from an affected weak, reused, or exposed password. Copy the existing password if you need to sign in, then generate and copy a replacement. Change it on the website first. After the site accepts it, choose **The website accepted it. Save to Liso**. Liso puts the previous password in the item's Password History. Locking clears the staged password. If switching to your browser locks Liso, use guided rotation with Liso and the browser visible together. Password Health features require Premium on Liso Cloud.

## Command palette

Press **Cmd+K** or **Ctrl+K**, or tap the search action in the Vault toolbar on your phone. Use Up and Down or Ctrl+P and Ctrl+N to move, Enter to open, and Escape to close. Prefix searches with `#` for tags, `/` for folders, or `>` for actions. For eligible items, Cmd/Ctrl+C copies the password, Cmd/Ctrl+Shift+C copies the username, and Cmd/Ctrl+T copies the current 2FA code. Vault protection and plan requirements still apply.

## AI Vault Organizer

Open **Settings → AI Vault Organizer** to enable this optional feature. Pick a vault, enter a model and endpoint, then review the exact request body before sending. The organizer supports an OpenAI-compatible model server and the Anthropic Messages API. When using a local server, choose a model that runs locally. HTTPS is required for providers outside loopback and for API keys. Web providers must allow requests from the browser, and the production web app requires an HTTPS endpoint.

The organizer sends selected metadata, such as titles, tags, folders and website domains, to the endpoint you confirm. You can opt in to include usernames for a request. It excludes protected items, password fields, notes, attachments and authentication secrets. An optional saved API key stays in device secure storage and is scoped to the account and endpoint. To remove a saved key, enter the original endpoint and select **Forget saved key for this endpoint**.

The model proposes changes for your review. Liso checks the proposals locally and applies only the ones you select. Password change suggestions open the guided rotation flow.
