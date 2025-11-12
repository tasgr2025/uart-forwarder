#!/usr/bin/env bash

set -e         # завершить скрипт при ошибке
stty -ctlecho  # не печать символ ^C при нажатии Ctrl+C

readonly HOST=${1:-127.0.0.1}

date_str=$(date "+%F %H-%M-%S")
this_host_tmp=( $(hostname -I) )
local_pid=""

REMOTE_USER="user"                          # Пользователь на удалённом узле.
REMOTE_PASS="12345678"                      # Пароль на удалённом узла.
REMOTE_HOST="192.168.56.2"                  # IP-адрес удалённого узла.
REMOTE_WAIT="NO"                            # Дожидаться появления удалённого узла.
LOCAL_LINK="/dev/ttyUSB0"                   # Порт UART на этом узле.
REMOTE_LINK="/home/${REMOTE_USER}/ttyUSB0"  # Порт UART на удалённом узле.
TCP_PORT="<случайный>"                      # TCP-Порт на котором будет доступен UART на этой машине.
PORT_LOW=1000                               # Нижний диапазон адресов портов.
PORT_HIGH=65535                             # Верхний диапазон адресов портов.
BAUDRATE="19200"                            # Скорость порта.
STOPBITS="1"                                # Количество стоп-битов.
PARITY="0"                                  # Чётность. 1 - есть, 0 - нет.
CHARBITS="8"                                # Бит на один символ
NOSHELL=""                                  # Не использовать оболочку, параметр ssh
LOG_EN=""                                   # Разрешить запись журнала
SILENT="NO"                                 # Разрешить вывод сообщений.
THIS_HOST=${this_host_tmp[0]}               # IP-адрес этого узла.
LOG_PATH="/home/${USER}/$(basename "$0") <дата время>.log"  # Путь к файлу журнала.
DEBUG_FLAGS=""
trap 'abort' SIGHUP SIGINT SIGQUIT SIGTERM
trap 'script_exit' EXIT


function usage()
{
  cat - <<EOF
Выполняет проброс заданного последовательного порта (например "/dev/ttyUSB0")
с локального узла на удалённый узел, в виде ссылки на устройство
(например "/home/user/ttyUSB0") на удалённом узле через TCP-соединение. Использование:
ttysshds [--user <имя>] [--pass <пароль>] [--host <IP-адрес>] [--local-link <путь>]
[--this-host <IP-адрес>] [--remote-link <путь>] [--port <N>] [--baud <N>] [--stopbits <N>]
[--charbits <5|6|7|8>] [--parity <1|0>] [--noshell] [--log] [--log-path <путь>]
--user           Пользователь на удалённом узле ("${REMOTE_USER}").
--pass           Пароль на удалённом узле ("${REMOTE_PASS}").
--host           IP-адрес удалённого узла ("${REMOTE_HOST}").
--this-host      IP-адрес этого узла ("${THIS_HOST}").
--tcp-port       TCP-порт для установки TCP-соединения (${TCP_PORT}).
--tcp-port-low   Нижняя граница диапазона TCP-портов (${PORT_LOW}).
--tcp-port-high  Верхняя граница диапазона TCP-портов (${PORT_HIGH}).
--local-link     UART-порт на этом узле ("${LOCAL_LINK}").
--remote-link    UART-порт на удалённом узле ("${REMOTE_LINK}").
--baud           Скорость UART-порта в битах за секунду (${BAUDRATE}).
--stopbits       Количество стоп-битов UART-порта (${STOPBITS}).
--parity         Если указан, включить генерацию четности на выходе и проверку четности на входе (${PARITY}).
--charbits       Бит на один символ UART-порта (${CHARBITS}).
--noshell        Если указан, то не использовать оболочку (<не указан>).
--log            Если указан, то будет вестись журнал (<не указан>).
--wait           Если указан, то будет дожидаться появления удалённого узла (<не указан>).
--silent         Если указан, то вывод сообщений производиться не будет (<не указан>)
--log-path       Путь к файлу журнала ("${LOG_PATH//$date_str/"<дата время>"}").
--debug          Флаги для отладки: \"-d\", \"-d -d\" или \"-d -d -d\" ("${DEBUG_FLAGS}").
EOF
  exit 0
}


# Преобразует скорости в бодах в код для ispeed/ospeed
function baud_to_code() {
    local baud_rate=$1
    # Таблица соответствия скоростей и кодов
    case $baud_rate in
        0)      echo 0 ;;
        50)     echo 1 ;;
        75)     echo 2 ;;
        110)    echo 3 ;;
        134)    echo 4 ;;
        150)    echo 5 ;;
        200)    echo 6 ;;
        300)    echo 7 ;;
        600)    echo 8 ;;
        1200)   echo 9 ;;
        1800)   echo 10 ;;
        2400)   echo 11 ;;
        4800)   echo 12 ;;
        9600)   echo 13 ;;
        19200)  echo 14 ;;
        38400)  echo 15 ;;
        57600)  echo 4097 ;;
        115200) echo 4098 ;;
        230400) echo 4099 ;;
        460800) echo 4100 ;;
        500000) echo 4101 ;;
        576000) echo 4102 ;;
        921600) echo 4103 ;;
        1000000) echo 4104 ;;
        1152000) echo 4105 ;;
        1500000) echo 4106 ;;
        2000000) echo 4107 ;;
        2500000) echo 4108 ;;
        3000000) echo 4109 ;;
        3500000) echo 4110 ;;
        4000000) echo 4111 ;;
        *)
            echo_date "ошибка: неподдерживаемая скорость: $baud_rate" >&2
            exit 1
            ;;
    esac
}


function echo_date() {
  if [[ ${SILENT} = "YES" ]]; then
    return
  fi
  local date_str
  date_str=$(date "+%F %H-%M-%S")
  echo "[${date_str}]" "$@"
}


function script_exit() {
  echo_date "скрипт \"$(basename "${0}")\" завершён"
}


# Возвращает случайное число от 0 до ($1-1) в глобальную переменную 'r'.
function rand() {
  local max=$((32768 / $1 * $1))
  while (((r = RANDOM) >= max)); do :; done
  r=$((r % $1))
}


# Проверяет, не отказываются ли TCP-соединения с $HOST на порту $1.
function connection_refused() {
  ! (echo "" >"/dev/tcp/${HOST}/${1}") &>/dev/null
}


function find_port() {
  local candidate
  while true; do
    candidate=$RANDOM
    if [[ "$candidate" -le "$PORT_LOW" ]]; then
      continue
    fi

    if [[ "$candidate" -ge "$PORT_HIGH" ]]; then
      continue
    fi

    if connection_refused $candidate; then
      echo $candidate
      break
    fi
done
}


function invalid_args() {
  cat - <<EOF
ошибка: "$1" - неверный аргумент. $(basename "$0") [-h|--help|/?] для подсказки
EOF
  exit 1
}


function abort() {
  echo_date "скрипт \"$(basename "${0}")\" прерван" >&2;
  if [[ ! "${local_pid}" = ""  ]]; then
    kill "${local_pid}" &> /dev/null
  fi
  exit 1
}


# Ждёт пока не уйдёт со связи
function wait_offline() {
    while ping -W 1 -c 1 "${REMOTE_HOST}" &> /dev/null; do
      sleep 5
    done
}


# Ждёт пока не появится на связи
function wait_online() {
    while ! ping -W 1 -c 1 "${REMOTE_HOST}" &> /dev/null; do
      sleep 5
    done
}


function check_online() {
  if ! ping -W 1 -c 1 "${REMOTE_HOST}" &> /dev/null; then
    echo_date "ошибка: нет связи с ${REMOTE_HOST}"
    exit 1
  fi
}


function do_forward() {
  local BAUDCODE
  echo_date "проброс \"${LOCAL_LINK}\" на ${THIS_HOST}:${TCP_PORT}"
  BAUDCODE="$(baud_to_code "${BAUDRATE}")"
  stty -F "${LOCAL_LINK}" "${BAUDRATE}"
  socat "${DEBUG_FLAGS}" sctp-listen:"${TCP_PORT}" "${LOCAL_LINK}",cs"${CHARBITS}",b"${BAUDRATE}",ispeed="${BAUDCODE}",ospeed="${BAUDCODE}",cstopb="${STOPBITS}",rawer,echo=0,ignbrk=1,parenb=${PARITY} &
  local_pid="$!"
  sleep 3
  echo_date "ссылка \"${REMOTE_LINK}\" на ${REMOTE_HOST}:${TCP_PORT}"
  (
  ${SSH_COMMAND} 'bash -s' << ENDSSH
socat sctp-connect:${THIS_HOST}:${TCP_PORT} PTY,link=${REMOTE_LINK},rawer,echo=0,ignbrk=1
ENDSSH
  ) &
}


function check_dependencies() {
  if ! which socat &> /dev/null; then
    echo_date "ошибка: socat на этом узле не установлен"
    exit 1
  fi

  if ! which stty &> /dev/null; then
    echo_date "ошибка: stty на этом узле не установлен"
    exit 1
  fi

  if ! which sshpass &> /dev/null; then
    echo_date "ошибка: sshpass на этом узле не установлен"
    exit 1
  fi

  if ! which ssh &> /dev/null ; then
    echo_date "ошибка: ssh на этом узле не установлен"
    exit 1
  fi

  if ! ls "${LOCAL_LINK}" &> /dev/null ; then
    echo_date "ошибка: порт UART \"${LOCAL_LINK}\" на этом узле не найден"
    exit 1
  fi

  if ${SSH_COMMAND} "which socat" &> /dev/null; then
    : # socat найден
  else
    echo_date "ошибка: socat на удалённом узле не найден"
    exit 1
  fi
}


# Производит разбор аргументов командной строки
parse_command_line_args() {
  while [ "$#" -gt "0" ]; do
    case "$1" in
      -h|--help|/?)
        usage
        ;;
      --local-link)
        LOCAL_LINK="$2"
        shift
        shift
        ;;
        --host)
        REMOTE_HOST="$2"
        shift
        shift
        ;;
      --remote-link)
        REMOTE_LINK="$2"
        shift
        shift
        ;;
      --user)
        REMOTE_USER="$2"
        shift
        shift
        ;;
      --pass)
        REMOTE_PASS="$2"
        shift
        shift
        ;;
      --noshell)
        NOSHELL="-N"
        shift
        ;;
      --log)
        LOG_EN="YES"
        shift
        ;;
      --debug)
        DEBUG_FLAGS="$2"
        shift
        shift
        ;;
      --log-path)
        LOG_PATH="$2"
        shift
        shift
        ;;
      --this-host)
        THIS_HOST="$2"
        shift
        shift
        ;;
      --tcp-port)
        TCP_PORT="$2"
        shift
        shift
        ;;
      --tcp-port-low)
        PORT_LOW="$2"
        shift
        shift
        ;;
      --tcp-port-high)
        PORT_HIGH="$2"
        shift
        shift
        ;;
      --baud)
        BAUDRATE="$2"
        shift
        shift
        ;;
      --charbits)
        CHARBITS="$2"
        shift
        shift
        ;;
      --stopbits)
        STOPBITS="$2"
        shift
        shift
        ;;
      --parity)
        PARITY="1"
        shift
        ;;
      --wait)
        REMOTE_WAIT="YES"
        shift
        ;;
      --silent)
        SILENT="YES"
        shift
        ;;
      --)
        shift
        break
        ;;
      ?)
        invalid_args "$1"
        break
        ;;
      *)
        invalid_args "$1"
        break
        ;;
    esac
  done
}


parse_command_line_args "$@"

# { Вывод этого скрипта в файл журнала и консоль одновременно
if [[ ${LOG_EN} = "YES" ]]; then
  # shellcheck disable=SC2015,SC2086
  test $1 = x$'\x00' && shift || { set -o pipefail ; ( exec 2>&1 ; $0 $'\x00' "$@" ) | tee "${LOG_PATH}" ; exit $? ; }
fi
# }

SSH_COMMAND="sshpass -p ${REMOTE_PASS} ssh ${REMOTE_USER}@${REMOTE_HOST} ${NOSHELL}"

if [[ ${REMOTE_WAIT} = "YES" ]]; then
  while true
  do
    echo_date "ожидание узла ${REMOTE_HOST}"
    wait_online
    check_dependencies
    TCP_PORT=$(find_port)
    do_forward
    wait_offline
    echo_date "узел ${REMOTE_HOST} отключён"
    kill ${local_pid}
  done
else
  check_online
  check_dependencies
  TCP_PORT=$(find_port)
  do_forward
  wait ${local_pid}
fi
