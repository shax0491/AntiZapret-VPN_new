#!/bin/bash
# Дописывает к спискам апстрима подсети этого репозитория (.github/download-extra), повторный запуск ничего не меняет.
set -e
cd "$(dirname "$0")"
for extra in download-extra/*.txt; do
	list="../setup/root/antizapret/download/${extra##*/}"
	[[ -f "$list" ]] || continue
	sed -i -e '$a\' "$list"
	while IFS= read -r net; do
		grep -qxF "$net" "$list" || echo "$net" >> "$list"
	done < <(grep -v '^#' "$extra")
done
