"""Reads WoW Forever recipe lists (skill colours, reagents, sources) from SeeMeta.

SeeMeta's profession pages list every Forever recipe with the four skill levels where it
turns orange / yellow / green / grey, built from the Forever 1.60.1 client. Blizzard's API
has no skill levels, so this is the source for them.

The page is parsed by structure, not by CSS class names, so cosmetic changes to the site
don't break it. Each recipe is a list item shaped like:

  <li>
    <a href="https://www.wowhead.com/forever/item=ID"> name [New] </a>
    <ul> <li><a href=".../item=REAGENT"><img alt="Name"> [count]</a></li> ... </ul>
    <p> orange yellow green grey </p>      (orange is blank for trainer recipes)
    <p> Source  <text or link> </p>
  </li>
"""
from __future__ import annotations

import re
import urllib.request
from html.parser import HTMLParser

PROFESSIONS = ("Alchemy", "Blacksmithing", "Enchanting", "Engineering", "Leatherworking",
               "Tailoring", "Mining", "Cooking", "First Aid")
# Enchanting's page also lists enchants cast onto gear (spell links, no item): they can't be
# sold on the AH, so only its item crafts (rods, wands, oils) are read.
PAGES = {p: "https://seemeta.com/en/wow-forever/professions/" + p.lower().replace(" ", "-")
         for p in PROFESSIONS}
ITEM_RE = re.compile(r"wowhead\.com/forever/item=(\d+)")
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
        "source", "track", "wbr"}
USER_AGENT = "Mozilla/5.0 (ForgeLedger personal crafting tool)"


class Node:
    __slots__ = ("tag", "attrs", "children", "parent")

    def __init__(self, tag, attrs=None, parent=None):
        self.tag, self.attrs, self.children, self.parent = tag, dict(attrs or {}), [], parent

    def elements(self):
        return [c for c in self.children if isinstance(c, Node)]

    def text(self) -> str:
        out = []
        for c in self.children:
            out.append(c.text() if isinstance(c, Node) else c)
        return "".join(out)

    def spaced_text(self) -> str:
        out = []
        for c in self.children:
            out.append(c.spaced_text() if isinstance(c, Node) else c)
        return " ".join(" ".join(out).split())

    def first_text(self) -> str:
        for c in self.children:
            if isinstance(c, Node):
                if c.tag in ("script", "style"):
                    continue
                t = c.first_text()
                if t:
                    return t
            elif c.strip():
                return c.strip()
        return ""

    def iter(self, tag=None):
        for c in self.children:
            if isinstance(c, Node):
                if tag is None or c.tag == tag:
                    yield c
                yield from c.iter(tag)


class _TreeBuilder(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("#root")
        self.cur = self.root

    def handle_starttag(self, tag, attrs):
        node = Node(tag, attrs, self.cur)
        self.cur.children.append(node)
        if tag not in VOID:
            self.cur = node

    def handle_startendtag(self, tag, attrs):
        self.cur.children.append(Node(tag, attrs, self.cur))

    def handle_endtag(self, tag):
        n = self.cur
        while n is not None and n.tag != tag:
            n = n.parent
        if n is not None and n.parent is not None:
            self.cur = n.parent

    def handle_data(self, data):
        if self.cur.tag not in ("script", "style"):
            self.cur.children.append(data)


def parse_page(html: str, profession: str) -> list[dict]:
    b = _TreeBuilder()
    b.feed(html)
    recipes, seen = [], set()
    for li in b.root.iter("li"):
        rec = _parse_recipe(li, profession)
        if rec and rec["item_id"] not in seen:
            seen.add(rec["item_id"])
            recipes.append(rec)
    return recipes


def _parse_recipe(li: Node, profession: str):
    kids = li.elements()
    link = next((k for k in kids if k.tag == "a" and ITEM_RE.search(k.attrs.get("href", ""))), None)
    if link is None:
        # Some layouts wrap the head in a div; look one level down.
        for k in kids:
            if k.tag in ("div", "span"):
                link = next((g for g in k.elements() if g.tag == "a"
                             and ITEM_RE.search(g.attrs.get("href", ""))), None)
                if link is not None:
                    break
    if link is None:
        return None
    lists = [k for k in li.iter() if k.tag in ("ul", "ol")]
    paras = [k for k in li.iter("p")]
    if not lists or not paras:
        return None

    skills = None
    for p in paras:
        skills = _skill_numbers(p)
        if skills:
            break
    if not skills:
        return None

    reagents = []
    for r_li in lists[0].elements():
        a = next((x for x in r_li.iter("a") if ITEM_RE.search(x.attrs.get("href", ""))), None)
        if a is None:
            continue
        rid = int(ITEM_RE.search(a.attrs["href"]).group(1))
        img = next(a.iter("img"), None)
        rname = (img.attrs.get("alt") if img is not None else "") or a.first_text()
        nums = re.findall(r"\b\d+\b", a.text())
        reagents.append([rid, int(nums[-1]) if nums else 1, rname.strip()])

    source, plan_id, plan_name = "", None, ""
    for p in paras:
        t = p.spaced_text()
        if t.lower().startswith("source"):
            source = t[len("source"):].strip(" :")
            plan = next((a for a in p.iter("a") if ITEM_RE.search(a.attrs.get("href", ""))), None)
            if plan is not None:
                plan_id = int(ITEM_RE.search(plan.attrs["href"]).group(1))
                plan_name = plan.spaced_text()
            break

    item_id = int(ITEM_RE.search(link.attrs["href"]).group(1))
    name = link.first_text()
    is_new = bool(re.search(r"New\s*$", " ".join(link.text().split()[:12]))) or \
        any(" ".join(e.text().split()) == "New" for e in link.iter())
    if name.endswith("New") and name != "New":
        name = name[:-3].strip()
    orange, yellow, _green, _grey = skills
    # Required skill: the orange level. Trainer recipes have none listed, so fall back to the
    # skill named on the plan, then to the yellow level (the trainer offers it by then at the
    # latest) and mark it as an estimate.
    required, estimated = orange, False
    if required is None:
        required = _learn_skill_from_source(source)
    if required is None:
        required, estimated = yellow, True
    return {
        "profession": profession,
        "item_id": item_id,
        "name": name,
        "new_in_forever": is_new,
        "required_skill": required,
        "required_estimated": estimated,
        "trainer": orange is None and plan_id is None,
        "source": source,
        "plan_item_id": plan_id,
        "plan_name": plan_name,
        "reagents": reagents,
    }


def _skill_numbers(p: Node):
    """Return (orange, yellow, green, grey) from a skill paragraph, else None."""
    cells = p.elements()
    if len(cells) < 3 or len(cells) > 4:
        return None
    vals = []
    for c in cells:
        t = " ".join(c.text().split())
        if re.fullmatch(r"\d{1,3}", t):
            vals.append(int(t))
        elif not re.search(r"\d", t):  # "Learned from a trainer" / blank orange slot
            vals.append(None)
        else:
            return None
    if sum(v is not None for v in vals) < 3:
        return None
    if len(vals) == 3:
        vals = [None] + vals
    if vals[0] is not None and any(v is None for v in vals[1:]):
        return None
    return tuple(vals)


def _learn_skill_from_source(source: str):
    m = re.search(r"skill (\d+)", source)
    return int(m.group(1)) if m else None


def fetch(profession: str, opener=None) -> list[dict]:
    url = PAGES[profession]
    if opener:
        html = opener(url)
    else:
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=60) as res:
            html = res.read().decode("utf-8", "replace")
    return parse_page(html, profession)
