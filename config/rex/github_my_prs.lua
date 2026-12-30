-- github_my_prs.lua
-- Open GitHub PRs authored by the signed-in user.
-- Loaded from init.lua with require("github_my_prs").
-- Command Palette: "GitHub: My Open PRs" (action name: github_my_prs)

local common = require("github_pr_common")

rex.action {
  name = "github_my_prs",
  title = "GitHub: My Open PRs",
  description = "自分が作成したオープンなGitHub PRを一覧し、選んだPRの操作を選ぶ",
  category = "GitHub",
  keywords = "github pr my authored open pull request",
  run = function(ctx, _args)
    local gh = common.resolve_gh()
    common.run_picker(ctx, {
      palette_title = "GitHub: My Open PRs",
      argv = {
        gh,
        "search",
        "prs",
        "--author=@me",
        "--state=open",
        "--limit",
        "100",
        "--json",
        "repository,number,title,url,isDraft,updatedAt",
      },
      error_id = "__github_my_prs_error__",
      empty_id = "__github_my_prs_empty__",
      error_title = "自分のPRを取得できませんでした",
      empty_title = "自分が作成したオープンなPRはありません",
      empty_subtitle = "gh search prs --author=@me --state=open",
      item = function(pr)
        local subtitle = common.repo_name(pr)
        if pr.isDraft then
          if subtitle ~= "" then
            subtitle = subtitle .. " · Draft"
          else
            subtitle = "Draft"
          end
        end
        return {
          id = pr.url,
          title = common.pr_label(pr),
          subtitle = subtitle,
          icon = "branch",
          detail = common.short_date(pr.updatedAt),
        }
      end,
    })
  end,
}
