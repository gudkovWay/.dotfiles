# dotfiles-private layout example

Place private overlays outside the public `.dotfiles` repository, under:

    ${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles-private/

Structure:

    keys/                           # local only, gitignored even in private repo!
        deepseek                    # raw key for DEEPSEEK_API_KEY
        zai                         # raw key for ZAI_API_KEY
    config/
        agents/work-repos.yaml      # private repo registry for post-merge-cleanup & hooks
        worktrunk/config.local.toml # private Worktrunk [projects.*] blocks merged by install.sh
        worktrunk/projects.local.json # project profiles for project-environment / dev-session / ui-session
        fish/conf.d/work-abbrs.fish # optional work shell abbreviations

Never commit real key values to any Git repository.
