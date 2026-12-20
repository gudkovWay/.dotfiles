source /usr/share/cachyos-fish-config/cachyos-config.fish

if status is-interactive
    abbr -a c   claude
    abbr -a lzg lazygit
    abbr -a lzd lazydocker

    abbr -a nrd 'npm run dev -w'

    abbr -a ga  'git add .'
    abbr -a gc  --set-cursor -- 'git commit -m "%"'
    abbr -a gpd 'git push origin dev'
    abbr -a gp  'git push origin'
    abbr -a n   'nvim'
    abbr -a l   'ls -la'
end

# Local AI caches (override with your preferred mount/path)
if not set -q HF_HOME
    set -gx HF_HOME "$HOME/storage/ai/cache/hf"
end
if not set -q TORCH_HOME
    set -gx TORCH_HOME "$HOME/storage/ai/cache/torch"
end
