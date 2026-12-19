# tools/git_pre_commit.sh — DOCS v2 прекоммит-гейт (установка: make docs-hook)
# Проверка целостности документации перед коммитом (tools/check_docs.nr).
# Коды: 0 = зелёный; 1 = новые расхождения (коммит заблокирован).
cd "$(git rev-parse --show-toplevel)" || exit 2
./ni tools/check_docs.nr
rc=$?
if [ $rc -ne 0 ]; then
    echo ""
    echo "DOCS CHECK FAILED — почини доки/ссылки, либо (после починки или"
    echo "осознанного принятия исторического хвоста) обнови ratchet-базлайн:"
    echo "    ./ni tools/check_docs.nr --record"
    echo "Спецификация: doc/docs_spec_v2.md"
fi
exit $rc