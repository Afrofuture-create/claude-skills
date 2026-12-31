# claude-skills

Claude skills for AfroFuture work.

## Skills

- **large-file-reader**: reads files too big to upload into Claude, such as brand guides, decks, long PDFs, office files, images and videos. It downloads Google Drive files of any size through the Drive API, then splits them into page images, text, skim sheets and color lists.
- **web-answer**: gets current, web-grounded answers with numbered sources from the Perplexity Agent API. Needs a Perplexity API key in `PERPLEXITY_API_KEY`.

## Install

Copy a skill folder into `~/.claude/skills/`:

```sh
git clone --depth 1 https://github.com/Afrofuture-create/claude-skills.git
mkdir -p ~/.claude/skills
cp -r claude-skills/skills/large-file-reader ~/.claude/skills/
cp -r claude-skills/skills/web-answer ~/.claude/skills/
```

The Drive download needs a Google API key with the Drive API enabled. Save it as a network secret for `www.googleapis.com` with header `x-goog-api-key`. Never commit the key to this repo.

web-answer reads its key from `PERPLEXITY_API_KEY`. Create one at https://console.perplexity.ai and export it in your own terminal, or in a cloud session save it as a network secret for `api.perplexity.ai`. Never commit it.
