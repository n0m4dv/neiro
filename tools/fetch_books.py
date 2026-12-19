#!/usr/bin/env python3
"""Загрузка русскоязычных PD-книг с Викитеки для корпуса neiromantik.

Одноразовая подготовка данных: НЕ является зависимостью `ni` и не вызывается
из `make test`. Источник — MediaWiki API ru.wikisource.org, только страницы
с лицензией PD (общественное достояние). Для каждой книги обходятся
подстраницы-глав (главные страницы — пустые индексы трансклюдий), raw
wikitext очищается от служебной разметки и сохраняется в out_dir.

Usage:
    python3 tools/fetch_books.py --out kokan/books --manifest models/neiromantik/BOOKS.md
    python3 tools/fetch_books.py --dry-run

Лицензии и точные URL страниц фиксируются в манифесте. Тексты не редактируются
содержательно: снимается только вики-разметка, орфография исходной редакции
сохраняется.
"""

import argparse
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

API = "https://ru.wikisource.org/w/api.php"
UA = "neiromantik-book-fetch/1.0 (public-domain corpus preparation)"

# name, author, license, prefix, regex for the part after prefix
BOOKS = [
    {
        "slug": "gogol_mertvye_dushi",
        "title": "Мёртвые души",
        "author": "Николай Васильевич Гоголь (1809—1852)",
        "license": "PD-old",
        "prefix": "Мёртвые души (Гоголь)/",
        "include": r"^(Том I|Том II)/",
        "skip": r"Примечания|Содержание",
        "source": "https://ru.wikisource.org/wiki/Мёртвые_души_(Гоголь)",
    },
    {
        "slug": "dostoevsky_prestuplenie",
        "title": "Преступление и наказание",
        "author": "Фёдор Михайлович Достоевский (1821—1881)",
        "license": "PD-old",
        "prefix": "Преступление и наказание (Достоевский)/",
        "include": r"^(Часть [IVX]+/Глава|Эпилог)",
        "skip": r"Примечания|Содержание",
        "source": "https://ru.wikisource.org/wiki/Преступление_и_наказание_(Достоевский)",
    },
    {
        "slug": "turgenev_ottsy_i_deti",
        "title": "Отцы и дети",
        "author": "Иван Сергеевич Тургенев (1818—1883)",
        "license": "PD-old-70",
        "prefix": "Отцы и дети (Тургенев)/",
        "include": r"^Глава \d+$",
        "skip": r"",
        "source": "https://ru.wikisource.org/wiki/Отцы_и_дети_(Тургенев)",
    },
    {
        "slug": "pushkin_onegin",
        "title": "Евгений Онегин (ПСС 1977, СО)",
        "author": "Александр Сергеевич Пушкин (1799—1837)",
        "license": "PD-old",
        "prefix": "Евгений Онегин (Пушкин)/ПСС 1977 (СО)/",
        "include": r"^(Глава|Посвящение|Отрывки)",
        "skip": r"Примечания",
        "source": "https://ru.wikisource.org/wiki/Евгений_Онегин_(Пушкин)",
    },
    # Война и мир (Толстой) на Викитеке НЕ включена: страницы глав —
    # перенаправления, а 'Том 1..4' трансклюдируют отсканированные PDF
    # (пространство имён Page:). Выгрузка требует отдельного OCR-пайплайна
    # и здесь не используется: четыре книги ниже дают >2.3M символов.
]


def api(params, post=False):
    """Один запрос к MediaWiki API с ретраями; возвращает dict.

    POST используется для длинных списков titles: GET упирается в
    HTTP 414 URI Too Long уже на 40 русскоязычных заголовках.
    """
    params = dict(params)
    params["format"] = "json"
    params["formatversion"] = "2"
    data = None
    url = API
    if post:
        data = urllib.parse.urlencode(params).encode("utf-8")
    else:
        url += "?" + urllib.parse.urlencode(params)
    last = None
    for attempt in range(7):
        try:
            req = urllib.request.Request(url, data=data, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=60) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            last = exc
            if exc.code in (429, 503) and attempt < 6:
                # Викитека ограничивает частоту: ждём progressively дольше
                time.sleep(8 * (attempt + 1))
                continue
            if attempt < 6:
                time.sleep(2 * (attempt + 1))
                continue
        except Exception as exc:  # network hiccup
            last = exc
            if attempt < 6:
                time.sleep(2 * (attempt + 1))
                continue
    raise RuntimeError("MediaWiki API failed: %s (%s)" % (url, last))


def list_subpages(prefix):
    titles, cont = [], {}
    while True:
        p = {
            "action": "query",
            "list": "allpages",
            "apprefix": prefix,
            "aplimit": "500",
            "apnamespace": "0",
        }
        p.update(cont)
        data = api(p)
        titles.extend(x["title"] for x in data["query"]["allpages"])
        if "continue" not in data:
            break
        cont = data["continue"]
    return titles


def fetch_wikitext(titles):
    """raw wikitext для списка страниц, POST-батчами по 20."""
    out = {}
    for i in range(0, len(titles), 20):
        batch = titles[i : i + 20]
        data = api(
            {
                "action": "query",
                "prop": "revisions",
                "rvprop": "content|ids",
                "rvslots": "main",
                "titles": "|".join(batch),
            },
            post=True,
        )
        for page in data["query"]["pages"]:
            if page.get("missing"):
                continue
            try:
                content = page["revisions"][0]["slots"]["main"]["content"]
            except (KeyError, IndexError):
                continue
            out[page["title"]] = {"pageid": page["pageid"], "text": content}
        time.sleep(1.2)  # дружелюбный темп к публичному API
    return out


def strip_templates(text, keep_args=True):
    """Снимает {{...}} с учётом вложенности. Шаблон Отексте (шапка) удаляется,
    у остальных сохраняются текстовые аргументы (иначе теряется Bodies текста,
    напр. {{F1|...|Весь текст главы}} у Пушкина)."""
    out = []
    i = 0
    while i < len(text):
        start = text.find("{{", i)
        if start < 0:
            out.append(text[i:])
            break
        out.append(text[i:start])
        depth, j = 0, start
        while j < len(text) - 1:
            if text.startswith("{{", j):
                depth += 1
                j += 2
            elif text.startswith("}}", j):
                depth -= 1
                j += 2
                if depth == 0:
                    break
            else:
                j += 1
        if depth != 0:  # незакрытый шаблон — оставляем как есть
            out.append(text[start:])
            break
        body = text[start + 2 : j - 2]
        # вложенные шаблоны уже внутри body — рекурсивно снимаем их аргументы
        parts = split_top(body, "|")
        name = parts[0].strip().lower().lstrip("|").strip()
        if name in ("отексте", "header", "шапка"):
            pass
        elif keep_args:
            kept = []
            for part in parts[1:]:
                part = strip_templates(part, keep_args=True)
                if "=" in part and re.match(r"^\s*[А-ЯA-Za-z_Ёё0-9]+\s*=", part):
                    continue  # именованный параметр вида | АВТОР=...
                part = part.strip()
                # служебные параметры шаблонов: номера строк/страниц (10, 28),
                # языки (fr/en) — не часть текста книги
                if re.fullmatch(r"\d{1,4}", part) or re.fullmatch(r"[a-z]{2,3}", part):
                    continue
                if part:
                    kept.append(part)
            if kept:
                out.append("\n".join(kept))
        i = j
    return "".join(out)


def split_top(s, delim):
    """split, не разрывающий {{...}}, [[...]] и [...] ."""
    parts, buf = [], []
    depth_curly = depth_square = depth_link = 0
    i = 0
    while i < len(s):
        if s.startswith("{{", i):
            depth_curly += 1
            buf.append("{{")
            i += 2
            continue
        if s.startswith("}}", i):
            depth_curly = max(0, depth_curly - 1)
            buf.append("}}")
            i += 2
            continue
        if s.startswith("[[", i):
            depth_square += 1
            buf.append("[[")
            i += 2
            continue
        if s.startswith("]]", i):
            depth_square = max(0, depth_square - 1)
            buf.append("]]")
            i += 2
            continue
        if s[i] == "[":
            depth_link += 1
        elif s[i] == "]":
            depth_link = max(0, depth_link - 1)
        if s.startswith(delim, i) and depth_curly == 0 and depth_square == 0 and depth_link == 0:
            parts.append("".join(buf))
            buf = []
            i += len(delim)
            continue
        buf.append(s[i])
        i += 1
    parts.append("".join(buf))
    return parts


def clean_wikitext(text):
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"<noinclude>.*?</noinclude>", "", text, flags=re.S | re.I)
    text = re.sub(r"<includeonly>.*?</includeonly>", "", text, flags=re.S | re.I)
    text = strip_templates(text)
    # медиа/категории — полностью, ссылки — заменяем на видимый текст
    text = re.sub(r"\[\[(?:File|Image|Категория|Category):.*?\]\]", "", text, flags=re.S | re.I)
    text = re.sub(r"\[\[([^\]\|]+)\|([^\]]+)\]\]", r"\2", text)
    text = re.sub(r"\[\[([^\]]+)\]\]", r"\1", text)
    text = re.sub(r"\[(?:https?|ftp)://[^\s\]]+\s+([^\]]+)\]", r"\1", text)
    text = re.sub(r"\[(?:https?|ftp)://[^\s\]]+\]", "", text)
    text = re.sub(r"<br\s*/?>", "\n", text, flags=re.I)
    text = re.sub(r"<ref[^>]*>.*?</ref>", "", text, flags=re.S | re.I)
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"(?m)^\s*=+\s*(.*?)\s*=+\s*$", r"\1", text)
    text = text.replace("'''", "").replace("''", "")
    text = html.unescape(text)
    for ch in ("\u00a0", "\u202f", "\u2009", "\u2002", "\u2003"):
        text = text.replace(ch, " ")
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r" *\n *", "\n", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    lines = []
    for ln in text.split("\n"):
        ln = ln.strip()
        # межъязыковые ссылки в подвале страницы (en:..., fr:...) — не текст книги
        if re.match(r"^[a-z]{2,3}(-[a-z]+)*:[^\s]", ln):
            continue
        lines.append(ln)
    text = "\n".join(lines).strip()
    return text


ROMAN = {"I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000}


def roman_int(s):
    s = s.upper()
    if s.isdigit():
        return int(s)
    total = 0
    for i, ch in enumerate(s):
        v = ROMAN.get(ch, 0)
        if i + 1 < len(s) and ROMAN.get(s[i + 1], 0) > v:
            total -= v
        else:
            total += v
    return total or 0


def sort_key(title):
    # Посвящение/вступление -> basics, главы -> основное тело,
    # приложения (Отрывки...) и эпилог — в конец.
    if "Посвящение" in title or "К читателю" in title:
        rank = 0
    elif "Отрывки" in title:
        rank = 2
    elif "Эпилог" in title:
        rank = 3
    else:
        rank = 1
    nums = []
    for m in re.finditer(r"(Том|Часть|Глава|Эпилог)[,/\s]+([IVXLCDM0-9]+)", title):
        nums.append(roman_int(m.group(2)))
    return (rank,) + tuple(nums) + (0,)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default="kokan/books", help="каталог для чистых текстов")
    ap.add_argument("--cache", default="kokan/books_cache", help="кэш raw wikitext")
    ap.add_argument("--manifest", default="models/neiromantik/BOOKS.md")
    ap.add_argument("--only", default="", help="только перечисленные через запятую slug'и")
    ap.add_argument("--force", action="store_true", help="игнорировать кэш")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    only = set(x.strip() for x in args.only.split(",") if x.strip()) if args.only else None
    os.makedirs(args.cache, exist_ok=True)
    os.makedirs(args.out, exist_ok=True)

    for book in BOOKS:
        if only is not None and book["slug"] not in only:
            continue
        slug = book["slug"]
        cache_path = os.path.join(args.cache, slug + ".json")
        text_path = os.path.join(args.out, slug + ".txt")
        meta_path = os.path.join(args.out, slug + ".meta.json")

        if os.path.exists(cache_path) and not args.force:
            with open(cache_path, encoding="utf-8") as f:
                cached = json.load(f)
            keep, pages = cached["titles"], cached["pages"]
            keep.sort(key=sort_key)  # порядок мог измениться с новой версией сортировки
            print("%s: %d pages (cache)" % (slug, len(keep)), flush=True)
        else:
            titles = list_subpages(book["prefix"])
            rel = [t[len(book["prefix"]) :] for t in titles]
            keep = [
                t
                for t, r in zip(titles, rel)
                if re.search(book["include"], r)
                and not (book["skip"] and re.search(book["skip"], r))
            ]
            keep.sort(key=sort_key)
            print("%s: %d pages" % (slug, len(keep)), flush=True)
            if not keep:
                raise RuntimeError("no pages for " + slug)
            pages = fetch_wikitext(keep)
            missing = [t for t in keep if t not in pages]
            if missing:
                print("  WARN missing pages: " + ", ".join(missing[:5]), file=sys.stderr)
            if not args.dry_run:
                with open(cache_path, "w", encoding="utf-8") as f:
                    json.dump({"titles": keep, "pages": pages}, f, ensure_ascii=False)
            time.sleep(1.0)

        chunks, raw_chars = [], 0
        skipped_redirects = []
        for t in keep:
            if t not in pages:
                continue
            raw = pages[t]["text"]
            # страницы-перенаправления не являются текстом книги
            if re.match(r"\s*#(REDIRECT|перенаправление)\b", raw, re.I):
                skipped_redirects.append(t)
                continue
            raw_chars += len(raw)
            body = clean_wikitext(raw)
            if body:
                chunks.append(body)
        if skipped_redirects:
            print("  skipped redirects: %d" % len(skipped_redirects), flush=True)
        text = "\n\n".join(chunks) + "\n"
        clean_chars = len(text)
        print(
            "  raw=%d clean=%d pages_saved=%d" % (raw_chars, clean_chars, len(chunks)),
            flush=True,
        )
        if not args.dry_run:
            with open(text_path, "w", encoding="utf-8") as f:
                f.write(text)
            with open(meta_path, "w", encoding="utf-8") as f:
                json.dump(
                    {
                        "slug": slug,
                        "title": book["title"],
                        "author": book["author"],
                        "license": book["license"],
                        "source": book["source"],
                        "pages": [
                            {"title": t, "pageid": pages[t]["pageid"]}
                            for t in keep
                            if t in pages
                        ],
                        "raw_chars": raw_chars,
                        "clean_chars": clean_chars,
                        "fetched": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
                    },
                    f,
                    ensure_ascii=False,
                    indent=1,
                )

    if args.dry_run:
        return

    metas = []
    for book in BOOKS:
        p = os.path.join(args.out, book["slug"] + ".meta.json")
        if os.path.exists(p):
            with open(p, encoding="utf-8") as f:
                metas.append(json.load(f))
    total = sum(m["clean_chars"] for m in metas)
    print("TOTAL clean chars = %d (%d books)" % (total, len(metas)))

    now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    os.makedirs(os.path.dirname(args.manifest) or ".", exist_ok=True)
    with open(args.manifest, "w", encoding="utf-8") as f:
        f.write("# Источники книг для корпуса neiromantik\n\n")
        f.write(
            "Загружено %s через `tools/fetch_books.py` (MediaWiki API "
            "`https://ru.wikisource.org/w/api.php`). Все тексты — **общественное "
            "достояние** (лицензия указана ниже), использование допустимо без "
            "ограничений с атрибуцией источника. Содержание не правилось: снята "
            "только служебная вики-разметка (шапки, шаблоны, ссылки, теги).\n\n"
            "Итого чистого текста: **%d символов** в %d книгах.\n\n" % (now, total, len(metas))
        )
        f.write("| книга | автор | лицензия | страниц | raw | clean | файл |\n")
        f.write("|---|---|---|---:|---:|---:|---|\n")
        for m in metas:
            f.write(
                "| [%s](%s) | %s | %s | %d | %d | %d | `%s/%s.txt` |\n"
                % (
                    m["title"],
                    m["source"],
                    m["author"],
                    m["license"],
                    len(m["pages"]),
                    m["raw_chars"],
                    m["clean_chars"],
                    args.out,
                    m["slug"],
                )
            )
        f.write("\n## Точные страницы\n\n")
        for m in metas:
            f.write("### %s (%s)\n\n" % (m["title"], m["license"]))
            for pg in m["pages"]:
                url = "https://ru.wikisource.org/wiki/" + urllib.parse.quote(
                    pg["title"].replace(" ", "_")
                )
                f.write("- [%s](%s) — pageid %d\n" % (pg["title"], url, pg["pageid"]))
            f.write("\n")
    print("manifest -> " + args.manifest)


if __name__ == "__main__":
    main()
