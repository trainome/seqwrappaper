--[[
paper-refnum.lua

Number citations in a supplement with the reference numbers of the main paper,
and (optionally) print the main paper's full reference list.

The main paper is read with pandoc, citations are collected in order of first
appearance (abstract first, then body; HTML comments and code are ignored),
and only keys present in the bibliography are counted (cross-references such
as @fig-x are skipped). Every citation in this document whose key is in the
bibliography is then replaced by plain text, e.g. "[3, 5–7]", or
"Gadbury et al. [12]" for narrative citations (@key).

The reference list is produced by citeproc from all references cited in the
paper, in the paper's order, using the paper's `csl`, `bibliography` and
`citation-abbreviations` (read from the paper's YAML). It is placed in a
`::: {#refs}` div if the supplement has one, otherwise appended at the end
under a "References" heading. Do not set `bibliography`/`csl` in the
supplement itself.

Metadata (in the supplement's YAML), all optional:
  paper-refnum:
    paper: paper.qmd          # main paper (default paper.qmd)
    bibliography: true        # print the full reference list (default true)
    title: References         # heading when appended at the end
]]

local stringify = pandoc.utils.stringify

local function read_file(path)
  local f = io.open(path, "r")
  if not f then error("paper-refnum.lua: cannot open " .. path) end
  local s = f:read("a")
  f:close()
  return s
end

local function base_dir()
  -- Under Quarto, pandoc's input is a temp file; use the original document.
  if quarto and quarto.doc and quarto.doc.input_file then
    return pandoc.path.directory(quarto.doc.input_file)
  end
  local inp = PANDOC_STATE.input_files[1]
  if inp and inp ~= "-" then return pandoc.path.directory(inp) end
  return "."
end

local function resolve(p, dir)
  if pandoc.path.is_absolute(p) then return p end
  return pandoc.path.normalize(pandoc.path.join({ dir or base_dir(), p }))
end

-- Read the paper; Quarto/knitr chunk fences (```{r}, ```{r, echo=FALSE}) are
-- not valid pandoc fence attributes, so normalise them to parse as code.
local function read_paper(path)
  local src = read_file(path):gsub("\r\n", "\n")
  src = ("\n" .. src):gsub("\n(%s*```+)%s*{%s*([%w_]+)[^}\n]*}", "\n%1%2"):sub(2)
  return pandoc.read(src, "markdown")
end

-- key -> narrative author string ("Smith", "Smith and Jones", "Smith et al.")
local function read_bib(path)
  local bib = pandoc.read(read_file(path), "bibtex")
  local refs = {}
  for _, r in ipairs(bib.meta.references or {}) do
    local id = stringify(r.id)
    local names = {}
    for _, a in ipairs(r.author or r.editor or {}) do
      local fam = a.family and stringify(a.family) or stringify(a.literal or a)
      table.insert(names, fam)
    end
    local au
    if #names == 0 then au = id
    elseif #names == 1 then au = names[1]
    elseif #names == 2 then au = names[1] .. " and " .. names[2]
    else au = names[1] .. " et al." end
    refs[id] = au
  end
  return refs
end

-- key -> number, following the paper's order of first citation
local function paper_numbers(doc, refs)
  local nums, order = {}, {}
  local function collect(el)
    for _, c in ipairs(el.citations) do
      local id = c.id
      if refs[id] and not nums[id] then
        table.insert(order, id)
        nums[id] = #order
      end
    end
  end
  local ab = doc.meta.abstract
  if ab then
    local blocks = pandoc.utils.type(ab) == "Inlines" and { pandoc.Plain(ab) } or ab
    pandoc.Div(blocks):walk({ Cite = collect })
  end
  doc:walk({ Cite = collect })
  return nums, order
end

-- The paper's reference list: citeproc over one citation per key, in order.
local function reference_list(order, paper_meta, paper_dir, bibpath)
  local blocks = pandoc.Blocks({})
  for _, id in ipairs(order) do
    blocks:insert(pandoc.Para({ pandoc.Cite({ pandoc.Str("@" .. id) },
      { pandoc.Citation(id, "NormalCitation") }) }))
  end
  local meta = { bibliography = bibpath, ["link-citations"] = false }
  for _, k in ipairs({ "csl", "citation-abbreviations" }) do
    if paper_meta[k] then meta[k] = resolve(stringify(paper_meta[k]), paper_dir) end
  end
  local out = pandoc.utils.citeproc(pandoc.Pandoc(blocks, meta))
  local list
  out.blocks:walk({ Div = function(d) if d.identifier == "refs" then list = d end end })
  if not list then return pandoc.Blocks({}) end
  -- Drop ids (avoid stray labels) and put a space after the "1." margin.
  list = list:walk({
    Div = function(d) d.identifier = ""; return d end,
    Span = function(s)
      if s.classes:includes("csl-left-margin") then
        s.content:insert(pandoc.Space())
        return s
      end
    end,
  })
  return list.content
end

-- {3,5,6,7,1} -> "1, 3, 5–7"
local function compress(list)
  table.sort(list)
  local out, i = {}, 1
  while i <= #list do
    local j = i
    while j < #list and list[j + 1] == list[j] + 1 do j = j + 1 end
    if j - i >= 2 then
      table.insert(out, list[i] .. "–" .. list[j])
    else
      for k = i, j do table.insert(out, tostring(list[k])) end
    end
    i = j + 1
  end
  return table.concat(out, ", ")
end

local refs, nums

local function cite(el)
  local handled = false
  for _, c in ipairs(el.citations) do
    if refs[c.id] then handled = true end
  end
  if not handled then return nil end -- cross-reference or unknown key

  local out = pandoc.Inlines({})
  local plain, seen = {}, {}
  local function num(id)
    local x = nums[id]
    if not x then
      io.stderr:write("[paper-refnum] WARNING: @" .. id ..
        " is not cited in the main paper\n")
      return "?" .. id
    end
    return x
  end

  for _, c in ipairs(el.citations) do
    local has_affix = #c.prefix > 0 or #c.suffix > 0
    if c.mode == "AuthorInText" then
      out:insert(pandoc.Str(refs[c.id] .. " [" .. tostring(num(c.id))))
      out:extend(c.suffix)
      out:insert(pandoc.Str("]"))
    elseif has_affix then
      out:insert(pandoc.Str("["))
      out:extend(c.prefix)
      if #c.prefix > 0 then out:insert(pandoc.Space()) end
      out:insert(pandoc.Str(tostring(num(c.id))))
      out:extend(c.suffix)
      out:insert(pandoc.Str("]"))
    else
      local x = num(c.id)
      if type(x) == "number" then
        if not seen[x] then seen[x] = true; table.insert(plain, x) end
      else
        out:insert(pandoc.Str("[" .. x .. "]"))
      end
    end
  end

  if #plain > 0 then
    if #out > 0 then out:insert(pandoc.Space()) end
    out:insert(pandoc.Str("[" .. compress(plain) .. "]"))
  end
  return out
end

function Pandoc(doc)
  local cfg = doc.meta["paper-refnum"] or {}
  local paper = resolve(cfg.paper and stringify(cfg.paper) or "paper.qmd")
  local paper_dir = pandoc.path.directory(paper)
  local pdoc = read_paper(paper)

  if not pdoc.meta.bibliography then
    error("paper-refnum.lua: no bibliography in " .. paper)
  end
  local bibpath = resolve(stringify(pdoc.meta.bibliography), paper_dir)
  refs = read_bib(bibpath)
  local order
  nums, order = paper_numbers(pdoc, refs)
  io.stderr:write("[paper-refnum] " .. #order ..
    " references numbered from " .. paper .. "\n")

  doc = doc:walk({ Cite = cite })

  if cfg.bibliography == false then return doc end
  local list = reference_list(order, pdoc.meta, paper_dir, bibpath)
  local placed = false
  doc = doc:walk({
    Div = function(d)
      if d.identifier == "refs" then
        placed = true
        d.content = list
        return d
      end
    end,
  })
  if not placed then
    local title = cfg.title and stringify(cfg.title) or "References"
    doc.blocks:insert(pandoc.Header(2, title, { "references", "unnumbered" }))
    doc.blocks:extend(list)
  end
  return doc
end
