# Working on Kura

Keep this repository focused on the Elixir backend. The Flutter reader consumes its API.

- Use Phoenix for HTTP endpoints and Ash for domain actions and authorization.
- Verify purchases with WooCommerce before granting access to paid content. Never trust a purchase claim from the Flutter client alone.
- Check reader access before serving private files from Cloudflare R2. Keep provider credentials on the server and out of Git.
- Update the README with setup and test commands when the application exists.

## Local development variables

Use `~/.config/kura/.env` to save and retrieve Kura development variables and locally generated secrets. Read only the variables needed for the task. Keep the file private (mode `0600`) and outside Git.

- Never store live passwords, production credentials, or user login details in this file. Leave PostgreSQL credentials under DevCore management.
- Preserve existing values unless rotation is explicitly authorized. Leave unknown provider settings empty.
- Never print secret values in chat, logs, or command output. Verify settings by name and presence only.
