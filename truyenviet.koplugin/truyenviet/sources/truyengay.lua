local Http = require("truyenviet/http_client")
local Util = require("truyenviet/helpers")
local ko_util = require("util")

local Source = {
    id = "truyengay",
    name = "Truyện Gay",
    kind = "text",
    mixed_kind = true,
    base_url = "https://truyengay.net",
    max_concurrent = 3,
}

local function requestHeaders(referer)
    return {
        ["Referer"] = referer or (Source.base_url .. "/"),
    }
end

function Source:getCoverHeaders()
    return requestHeaders()
end

local function pickBestImgUrl(img_tag)
    if type(img_tag) ~= "string" or img_tag == "" then
        return nil
    end
    local srcset = Util.getAttribute(img_tag, "data-srcset")
        or Util.getAttribute(img_tag, "srcset")
    if srcset and srcset ~= "" then
        local best_url
        local best_width = -1
        for entry in srcset:gmatch("[^,]+") do
            local url_part, width_str = entry:match("^%s*(%S+)%s+(%d+)w%s*$")
            if not url_part then
                url_part = entry:match("^%s*(%S+)")
            end
            if url_part and url_part ~= "" and not url_part:find("^data:") then
                local w = tonumber(width_str) or 0
                if w >= best_width then
                    best_width = w
                    best_url = url_part
                end
            end
        end
        if best_url then
            return best_url
        end
    end
    local candidates = {
        Util.getAttribute(img_tag, "data-src"),
        Util.getAttribute(img_tag, "data-lazy-src"),
        Util.getAttribute(img_tag, "src"),
    }
    for index = 1, 3 do
        local url = candidates[index]
        if url and url ~= "" and not url:find("^data:") then
            return url
        end
    end
    return nil
end

local function parseGenres(html, base_url)
    local genres = Util.parseGenres(html, base_url)
    local all_url = base_url .. "/truyen/"
    local result = {
        {
            name = "Tất cả truyện mới",
            url = all_url,
        },
    }
    for _, genre in ipairs(genres) do
        if genre.url ~= all_url then
            table.insert(result, genre)
        end
    end
    return result
end

local function parseTotalPages(html, page)
    local raw = tostring(html or "")
    local min_page = page or 1
    local total_from_count = 1
    local count_str = raw:match("Có%s+(%d+)%s+[Tt]ruyện")
        or raw:match("(%d+)%s+results?%s+for")
    local count = tonumber(count_str)
    if count and count > 0 then
        total_from_count = math.max(1, math.ceil(count / 20))
    end
    return math.max(total_from_count, Util.maxPage(raw, min_page))
end

local function extractCardStory(self, card_html)
    local title_block = card_html:match('<div[^>]-class="[^"]*post%-title[^"]*"[^>]*>([%s%S]-)</div>')
    local anchor_attrs, anchor_inner
    if title_block then
        anchor_attrs, anchor_inner = title_block:match("<a([^>]*)>([%s%S]-)</a>")
    end
    if not anchor_attrs then
        for a_attrs, a_inner in card_html:gmatch("<a([^>]*)>([%s%S]-)</a>") do
            local href = Util.getAttribute(a_attrs, "href")
            if href and href:find("/truyen/", 1, true) and not href:find("/chuong%-", 1, false) then
                anchor_attrs = a_attrs
                anchor_inner = a_inner
                break
            end
        end
    end
    if not anchor_attrs then
        return nil
    end
    local href = Util.getAttribute(anchor_attrs, "href")
    if not href or not href:find("/truyen/", 1, true) then
        return nil
    end
    local title = Util.stripTags(anchor_inner or "")
    if title == "" then
        title = Util.getAttribute(anchor_attrs, "title") or ""
    end
    title = Util.decodeHtml(Util.trim(title))
    if title == "" then
        return nil
    end
    local img_tag = card_html:match("(<img[^>]*>)")
    local cover = pickBestImgUrl(img_tag)
    return {
        source_id = self.id,
        title = title,
        url = Util.absoluteUrl(self.base_url, href),
        cover_url = cover and Util.absoluteUrl(self.base_url, cover) or nil,
        kind = self.kind,
    }
end

local function collectCardsByMarker(self, scope_html, marker, stories)
    local pos = 1
    while true do
        local start_at = scope_html:find(marker, pos, true)
        if not start_at then
            break
        end
        local next_at = scope_html:find(marker, start_at + 1, true)
        local card_html = scope_html:sub(start_at, (next_at or (#scope_html + 1)) - 1)
        pos = next_at or (#scope_html + 1)
        local story = extractCardStory(self, card_html)
        if story then
            table.insert(stories, story)
        end
    end
end

function Source:parseSearch(html)
    local raw = tostring(html or "")
    local stories = {}

    collectCardsByMarker(self, raw, 'class="row c-tabs-item__content', stories)

    if #stories == 0 then
        local main_start = raw:find('class="main-col-inner', 1, true) or 1
        local sidebar_start = raw:find('class="sidebar-col', main_start, true)
        local detail_scope = raw:sub(main_start, (sidebar_start or (#raw + 1)) - 1)
        collectCardsByMarker(self, detail_scope, 'class="page-item-detail', stories)
    end

    return Util.uniqueBy(stories, "url")
end

function Source:search(query)
    local trimmed = Util.trim(query)
    if trimmed == "" then
        return {}
    end
    local encoded = ko_util.urlEncode(trimmed):gsub("%%20", "+")
    local url = self.base_url .. "/?s=" .. encoded .. "&post_type=wp-manga"
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    return self:parseSearch(html)
end

function Source:parseListing(html, page)
    page = page or 1
    return {
        stories = self:parseSearch(html),
        genres = parseGenres(html, self.base_url),
        page = page,
        total_pages = parseTotalPages(html, page),
    }
end

function Source:getCompleted(page)
    page = page or 1
    local url
    if page > 1 then
        url = self.base_url .. "/page/" .. page .. "/?s=&post_type=wp-manga&status%5B%5D=end&m_orderby=latest"
    else
        url = self.base_url .. "/?s=&post_type=wp-manga&status%5B%5D=end&m_orderby=latest"
    end
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    local result = self:parseListing(html, page)
    result.title = "Truyện đã hoàn thành"
    return result
end

function Source:getGenre(genre, page)
    page = page or 1
    local url = Util.withTrailingSlash(genre.url)
    if page > 1 then
        url = url .. "page/" .. page .. "/"
    end
    local html, err = Http:get(url, requestHeaders())
    if not html then
        return nil, err
    end
    local result = self:parseListing(html, page)
    result.title = genre.name
    result.genre = genre
    return result
end

local function normalizeStatus(status_text)
    local clean = Util.trim(Util.stripTags(status_text))
    if clean == "" then
        return nil
    end
    local lower = clean:lower()
    if lower:find("ongoing", 1, true) then
        return "Đang ra"
    elseif lower:find("completed", 1, true) or lower == "end" or lower:find("hoàn", 1, true) then
        return "Hoàn thành"
    end
    return clean
end

function Source:parseStoryDetails(html)
    local raw = tostring(html or "")
    local author_html = raw:match('<div[^>]-class="[^"]*author%-content[^"]*"[^>]*>([%s%S]-)</div>')
    local genres_html = raw:match('<div[^>]-class="[^"]*genres%-content[^"]*"[^>]*>([%s%S]-)</div>')
    local desc_html = raw:match('<div[^>]-class="[^"]*summary__content[^"]*"[^>]*>([%s%S]-)</div>')
        or raw:match('<div[^>]-class="[^"]*description%-summary[^"]*"[^>]*>([%s%S]-)</div>')
    local cover_html = raw:match('<div[^>]-class="[^"]*summary_image[^"]*"[^>]*>([%s%S]-)</div>')
    local cover_tag = cover_html and cover_html:match("(<img[^>]*>)")
    local cover = pickBestImgUrl(cover_tag)
        or Util.getMetaContent(raw, "property", "og:image")

    local status_html = raw:match('Tình trạng%s*</h%d>%s*</div>%s*<div[^>]-class="[^"]*summary%-content[^"]*"[^>]*>([%s%S]-)</div>')
        or raw:match('Status%s*</h%d>%s*</div>%s*<div[^>]-class="[^"]*summary%-content[^"]*"[^>]*>([%s%S]-)</div>')

    local genres = {}
    if genres_html then
        for anchor_html in genres_html:gmatch("<a[^>]*>([%s%S]-)</a>") do
            local name = Util.trim(Util.stripTags(anchor_html))
            if name ~= "" then
                table.insert(genres, name)
            end
        end
    end

    local author = Util.trim(Util.stripTags(author_html))
    if author == "" or author:lower() == "updating" or author:lower() == "đang cập nhật" then
        author = nil
    end
    local description = Util.stripTags(desc_html)
    if description == "" then
        description = Util.getMetaContent(raw, "name", "description")
            or Util.getMetaContent(raw, "property", "og:description")
            or ""
    end

    return {
        author = author,
        status = normalizeStatus(status_html),
        genres = genres,
        description = description,
        cover_url = cover and Util.absoluteUrl(self.base_url, cover) or nil,
    }
end

function Source:getStoryDetails(story)
    if type(story) == "table" and type(story.details) == "table" and story.details.description then
        return story.details
    end
    local html, err = Http:get(story.url, requestHeaders())
    if not html then
        return nil, err
    end
    return self:parseStoryDetails(html)
end

function Source:parseChaptersHtml(html, story)
    local raw_list = {}
    for item_html in tostring(html or ""):gmatch('<li[^>]-class="[^"]*wp%-manga%-chapter[^"]*"[^>]*>([%s%S]-)</li>') do
        local anchor_attrs, anchor_inner = item_html:match("<a([^>]*)>([%s%S]-)</a>")
        local href = anchor_attrs and Util.getAttribute(anchor_attrs, "href") or nil
        local title = Util.trim(Util.decodeHtml(Util.stripTags(anchor_inner or "")))
        if title == "" and anchor_attrs then
            title = Util.trim(Util.decodeHtml(Util.getAttribute(anchor_attrs, "title") or ""))
        end
        if href and title ~= "" then
            table.insert(raw_list, {
                title = title,
                url = Util.absoluteUrl(self.base_url, href),
                source_id = self.id,
                story_url = story.url,
                kind = self.kind,
            })
        end
    end
    local unique = Util.uniqueBy(raw_list, "url")
    local chapters = {}
    for i = #unique, 1, -1 do
        table.insert(chapters, unique[i])
    end
    return chapters
end

function Source:parseStoryPage(html, story, page, chapters_html)
    local raw = tostring(html or "")
    story.details = self:parseStoryDetails(raw)
    if (not story.cover_url or story.cover_url == "") and story.details and story.details.cover_url then
        story.cover_url = story.details.cover_url
    end
    local chapters = self:parseChaptersHtml(chapters_html or raw, story)
    return {
        story = story,
        chapters = chapters,
        page = 1,
        total_pages = 1,
    }
end

function Source:getStoryPage(story, page)
    local html, err = Http:get(story.url, requestHeaders())
    if not html then
        return nil, err
    end
    local chapters = self:parseChaptersHtml(html, story)
    local chapters_html
    if #chapters == 0 then
        local ajax_url = Util.withTrailingSlash(story.url) .. "ajax/chapters/"
        local ajax_body, ajax_err = Http:request("POST", ajax_url, "", {
            ["Referer"] = story.url,
            ["X-Requested-With"] = "XMLHttpRequest",
            ["Content-Length"] = "0",
        })
        if not ajax_body then
            return nil, ajax_err or "Không tải được danh sách chương"
        end
        chapters_html = ajax_body
    end
    return self:parseStoryPage(html, story, page or 1, chapters_html)
end

local function extractReadingBlock(html)
    local _, open_end = html:find('<div[^>]-class="[^"]*reading%-content[^"]*"[^>]*>')
    if not open_end then
        return nil
    end
    local end_at = html:find('<div[^>]-id="text%-chapter%-toolbar"', open_end + 1)
        or html:find('<div[^>]-class="[^"]*entry%-header', open_end + 1)
        or html:find('<div[^>]-class="[^"]*c%-select%-bottom', open_end + 1)
        or (#html + 1)
    return html:sub(open_end + 1, end_at - 1)
end

function Source:parseChapter(html, chapter)
    local raw = tostring(html or "")
    local reading_block = extractReadingBlock(raw)
    if not reading_block then
        return nil, "Không tìm thấy nội dung chương"
    end

    local title = raw:match('<h1[^>]-id="chapter%-heading"[^>]*>([%s%S]-)</h1>')
    if not title then
        local breadcrumb = raw:match('<ol[^>]-class="[^"]*breadcrumb[^"]*"[^>]*>([%s%S]-)</ol>')
        if breadcrumb then
            title = breadcrumb:match('<li[^>]-class="[^"]*active[^"]*"[^>]*>([%s%S]-)</li>')
        end
    end
    title = Util.trim(Util.decodeHtml(Util.stripTags(title or "")))
    if title == "" then
        title = chapter.title
    end

    local previous_url, next_url
    for anchor_attrs in raw:gmatch("<a([^>]*)>") do
        local cls = Util.getAttribute(anchor_attrs, "class") or ""
        local href = Util.getAttribute(anchor_attrs, "href")
        if href and href ~= "#" and not href:find("^javascript:") then
            if cls:find("prev_page", 1, true) then
                previous_url = previous_url or Util.absoluteUrl(self.base_url, href)
            elseif cls:find("next_page", 1, true) then
                next_url = next_url or Util.absoluteUrl(self.base_url, href)
            end
        end
    end

    local text_html = reading_block
    local _, left_end = reading_block:find('<div[^>]-class="[^"]*text%-left[^"]*"[^>]*>')
    if left_end then
        local last_close = reading_block:match(".*()</div>")
        if last_close and last_close > left_end then
            text_html = reading_block:sub(left_end + 1, last_close - 1)
        else
            text_html = reading_block:sub(left_end + 1)
        end
    end

    if Util.stripTags(text_html) ~= "" then
        return {
            title = title,
            content = Util.sanitizeContentHtml(text_html),
            previous_url = previous_url,
            next_url = next_url,
            url = chapter.url,
            kind = "text",
        }
    end

    local images = {}
    local seen = {}
    for img_tag in reading_block:gmatch("(<img[^>]*>)") do
        local img_url = Util.getAttribute(img_tag, "data-src")
            or Util.getAttribute(img_tag, "data-lazy-src")
            or Util.getAttribute(img_tag, "src")
        if img_url and img_url ~= "" and not img_url:find("^data:") then
            local abs = Util.absoluteUrl(self.base_url, img_url)
            if abs and not seen[abs] then
                seen[abs] = true
                table.insert(images, { urls = { abs } })
            end
        end
    end

    if #images > 0 then
        return {
            title = title,
            images = images,
            previous_url = previous_url,
            next_url = next_url,
            url = chapter.url,
            referer = chapter.url,
            kind = "comic",
        }
    end

    return nil, "Không tìm thấy nội dung chương"
end

function Source:getChapter(chapter)
    if type(chapter) ~= "table" or not chapter.url then
        return nil, "URL chương không hợp lệ"
    end
    local html, err = Http:get(chapter.url, requestHeaders(chapter.story_url))
    if not html then
        return nil, err
    end
    return self:parseChapter(html, chapter)
end

function Source:getChapterAsync(chapter)
    if type(chapter) ~= "table" or not chapter.url then
        return nil, "URL chương không hợp lệ"
    end
    local html, err = Http:requestAsync("GET", chapter.url, nil, requestHeaders(chapter.story_url))
    if not html then
        return nil, err
    end
    return self:parseChapter(html, chapter)
end

return Source
