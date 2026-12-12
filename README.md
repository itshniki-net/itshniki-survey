# itshniki-survey

Опрос АТС FreePBX/Asterisk для расчёта нагрузки и стоимости работ (ИП «IT-шники»).

Скрипт только читает: ничего не меняет, не устанавливает и не перезапускает. В отчёт не попадают пароли, номера телефонов, IP-адреса и имена хостов.

Запуск от root:

    curl -fsSL https://raw.githubusercontent.com/itshniki-net/itshniki-survey/main/itshniki-survey.sh -o survey.sh && bash survey.sh "Название компании"

Результат: два файла в /root — `itshniki-survey-<дата>.txt` и `.json`. Пришлите оба. Скрипт можно удалить.
