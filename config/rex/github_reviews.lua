-- github_reviews.lua
-- Open GitHub PRs where the signed-in user is directly requested by name.
-- Loaded from init.lua with require("github_reviews").
-- Command Palette: "GitHub: Review Requested PRs" (action name: github_review_prs)

local common = require("github_pr_common")

rex.action {
  name = "github_review_prs",
  title = "GitHub: Review Requested PRs",
  description = "自分がユーザー名で直接レビュー依頼されているオープンなGitHub PRだけを一覧し、選んだPRの操作を選ぶ（チーム宛ての依頼は含めない）",
  category = "GitHub",
  keywords = "github pr review requested pull request",
  run = function(ctx, _args)
    local gh = common.resolve_gh()
    common.run_picker(ctx, {
      palette_title = "GitHub: Review Requested PRs",
      argv = {
        gh,
        "search",
        "prs",
        "user-review-requested:@me",
        "--state=open",
        "--limit",
        "100",
        "--json",
        "repository,number,title,author,url,isDraft,updatedAt",
      },
      error_id = "__github_review_prs_error__",
      empty_id = "__github_review_prs_empty__",
      error_title = "レビュー依頼のPRを取得できませんでした",
      empty_title = "レビュー依頼中のオープンなPRはありません",
      empty_subtitle = "gh search prs user-review-requested:@me --state=open",
      item = function(pr)
        local parts = {}
        local repo = common.repo_name(pr)
        local author = common.author_login(pr)
        if repo ~= "" then
          table.insert(parts, repo)
        end
        if author ~= "" then
          table.insert(parts, author)
        end
        return {
          id = pr.url,
          title = common.pr_label(pr),
          subtitle = table.concat(parts, " · "),
          icon = "branch",
          detail = common.short_date(pr.updatedAt),
        }
      end,
    })
  end,
}
