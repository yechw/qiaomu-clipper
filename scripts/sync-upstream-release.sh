#!/usr/bin/env bash
set -euo pipefail

fail() {
    echo "::error::$*" >&2
    if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
        printf '\n**同步停止**：%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"
    fi
    exit 1
}

mode=$1
tag=$2
[[ $mode == prepare || $mode == publish ]] || fail "未知的同步操作：$mode"
[[ $tag =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "请确认上游正式版标签的格式：$tag"

git fetch --no-tags origin \
    '+refs/heads/main:refs/remotes/origin/main' \
    '+refs/heads/custom:refs/remotes/origin/custom'
git fetch --no-tags https://github.com/joeseesun/qiaomu-clipper.git \
    '+refs/heads/main:refs/remotes/upstream/main' \
    "+refs/tags/$tag:refs/upstream-release"

main_base=$(git rev-parse origin/main)
custom_base=$(git rev-parse origin/custom)
release=$(git rev-parse 'refs/upstream-release^{commit}')
git merge-base --is-ancestor "$release" upstream/main || fail "上游 $tag 的提交不在上游 main 的历史中，需要核对发布来源。"

main_target=$main_base
if git merge-base --is-ancestor "$main_base" "$release"; then
    main_target=$release
elif ! git merge-base --is-ancestor "$release" "$main_base"; then
    fail "fork 的 main 与上游 $tag 已分叉，需要决定如何恢复跟踪。"
fi

if [[ $mode == publish ]]; then
    [[ $main_base == "$TESTED_MAIN" && $custom_base == "$TESTED_CUSTOM" && $release == "$TESTED_RELEASE" ]] ||
        fail "检查期间分支或标签发生了变化，请在最新提交上重跑。"
fi

git switch --detach "$custom_base"
if ! git merge-base --is-ancestor "$release" HEAD; then
    if ! git -c user.name='github-actions[bot]' \
        -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
        merge --no-ff --no-edit -m "Merge upstream Qiaomu Clipper $tag" "$release"; then
        conflicts=$(git diff --name-only --diff-filter=U)
        [[ -z $conflicts ]] || printf '\n冲突文件：\n%s\n' "$conflicts" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
        fail "无法自动将上游 $tag 合并到 custom，请查看合并日志并决定如何处理。"
    fi
fi

candidate=$(git rev-parse HEAD)
tree=$(git rev-parse 'HEAD^{tree}')
if [[ $mode == publish ]]; then
    [[ $tree == "$TESTED_TREE" ]] || fail "待发布内容与通过检查的内容不同，请重跑。"
    git -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
        push --atomic origin "$main_target:refs/heads/main" "$candidate:refs/heads/custom"
    printf '已同步上游 %s 到 fork 的 main 和 custom。\n' "$tag" >> "$GITHUB_STEP_SUMMARY"
else
    changed=false
    if [[ $main_target != "$main_base" || $candidate != "$custom_base" ]]; then
        changed=true
    else
        printf 'main 和 custom 均已包含上游正式版 %s。\n' "$tag" >> "$GITHUB_STEP_SUMMARY"
    fi
    {
        printf 'changed=%s\n' "$changed"
        printf 'main=%s\n' "$main_base"
        printf 'custom=%s\n' "$custom_base"
        printf 'release=%s\n' "$release"
        printf 'tree=%s\n' "$tree"
    } >> "$GITHUB_OUTPUT"
fi
