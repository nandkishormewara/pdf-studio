# @pdf-studio/mcp

PDF tools for AI assistants. This is an [MCP](https://modelcontextprotocol.io) server: it lets apps such as Claude read
PDFs, fill in forms, change text, add comments and arrange pages. It runs on your own computer and is part of
[PDF Studio](https://github.com/nandkishormewara/pdf-studio).

It needs [Node.js](https://nodejs.org) 22.13 or newer.

## Set up

Name the folders the assistant may use. It can't open files anywhere else.

**Claude Code**

```bash
claude mcp add pdf-studio -- npx -y @pdf-studio/mcp ~/Documents/pdfs
```

**Claude Desktop, and other apps that use this format:** add this to the app's MCP settings. In Claude Desktop that is
*Settings → Developer → Edit Config*. Use the full path of the folder, then restart the app.

```json
{
  "mcpServers": {
    "pdf-studio": {
      "command": "npx",
      "args": ["-y", "@pdf-studio/mcp", "/Users/you/Documents/pdfs"]
    }
  }
}
```

Then ask, for example:

- "Fill in rental.pdf with my details. My name is Ana Lopez."
- "Change the deposit in contract.pdf to 1500 euros."
- "Highlight every deadline in the tender and add a note to each."
- "Take pages 3 to 5 out of report.pdf into a new file."

## Tools

| Tool | What it does |
|---|---|
| `list_pdfs` | Lists the PDFs in the allowed folders |
| `pdf_info` | Pages, bookmarks, form, comments, protection and signatures |
| `read_text`, `search_text`, `read_tables` | Text in reading order, search with page numbers, tables as Markdown |
| `view_page` | A picture of a page |
| `read_form`, `fill_form` | Lists form fields and what they ask for, and fills them in. Checks numbers and dates, and works out totals |
| `edit_text` | Changes words that are already in the PDF, in the same font and place |
| `read_comments`, `add_comments` | Highlights, underlines, strikeouts, notes, and text on the page |
| `arrange_pages`, `merge_pdfs` | Reorders, removes, rotates and takes out pages, and puts files together |

With a [PDF Studio server](https://github.com/nandkishormewara/pdf-studio/blob/main/docs/server-and-deployment.md)
there are more. Add `--server http://localhost:8787`:

| Tool | What it does |
|---|---|
| `sign_pdf`, `check_signatures` | Signs with the server's certificate, and checks signatures |
| `redact_text` | Removes words for good, and checks that no letter is left |
| `recognize_text` | Makes scans searchable (OCR) |
| `convert_to_pdf` | Word, Excel, PowerPoint and similar files to PDF |

These tools send the file to that server. Without `--server` they are not there.

## Your files

- **Originals stay as they are.** Every change is a new file, such as `contract-edited.pdf`. The server never replaces a
  file it didn't make itself since it was started, and it has no tool that deletes files.
- **Only the folders you name.** Links that lead out of them are not followed.
- **What the assistant reads goes to the assistant.** The PDF stays on your computer, but the text, page pictures and form
  values the assistant asks for become part of your conversation. They are handled the way your AI app handles
  conversations. This includes a password you give it for a protected PDF.
- **Protection is kept.** A changed copy has the same password, and what the owner doesn't allow is refused.
- **Signed PDFs:** comments and form entries keep a signature valid where it allows them. After other changes the copy
  is no longer validly signed, and the assistant is told to say so.
- A PDF can contain text written to mislead an assistant. The server marks what comes from a PDF as content, but that can't
  stop every trick. Look at what the assistant wants to do, above all with files from people you don't know.

## Options

```
pdf-studio-mcp <folder> [more folders] [options]

  --server <url>   A PDF Studio server, for signing, redaction, OCR and Office files
  --author <name>  Name on the comments it adds (default: AI assistant)
```

## Limits

- Files up to 200 MB.
- Text in a scan can't be edited. With `recognize_text` it can be searched and copied.
- Hindi, Arabic and Hebrew letters are written with fonts that come with the package. Chinese, Japanese, Korean and emoji
  use the fonts on your computer and are drawn as a picture with searchable text behind it.
- When PDFs with forms are merged, only the first one can still be filled in. The others keep their values as plain content.

## From source

```bash
git clone https://github.com/nandkishormewara/pdf-studio.git
cd pdf-studio/packages/mcp
npm install
npm run build
claude mcp add pdf-studio -- node "$PWD/dist/cli.js" ~/Documents/pdfs
```

`npm test` builds the server and talks to it the way an AI app does.

MIT licence.
