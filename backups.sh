#!/bin/bash

HOME=/home/musa
DEVICES=$(( $(adb devices | grep -v '^$' | wc -l) - 1 ))
MY_PHONE_MODEL="SM_A325F"
USER_NAME="u0_a64"
SOURCE="~/storage/shared/Download"
DEST="/mnt/c/Users/TRUser/My_Phone"
PORT=8022
LOCAL_TMP="$HOME/phone_tmp_backups" 
LOGDIR="$HOME/phone_sync_logs"
LOGFILE="${LOGDIR}/sync-$(date +'%Y%m%d').log"
LOCKFILE="/var/lock/sync_phone.lock"
declare MY_IP_ADDRESS
declare RSYNC_FAILURE

echo -e "Number of devices connected $(( $DEVICES )).\n" | tee -a "$LOGFILE"

CONNECT_DEVICES() {
    echo "Connecting to devices..." | tee -a "$LOGFILE"
    COUNT=0
    nmap -sn 192.168.8.0/24 | grep -o 192\.168\.8\.10[0-9] \
    | while read -r IP; do
        (( COUNT++ ))
        sleep 1
        echo -e "\n$COUNT. Trying $IP" | tee -a "$LOGFILE"
        CONNECTION=$(adb connect $IP)
        if [[ $CONNECTION =~ 'connected' ]]; then
            echo ✓ Connected to device: $IP | tee -a "$LOGFILE"
        else 
            echo ✗ Failed to connect to device: $IP | tee -a "$LOGFILE"
        fi
      done

    OFFLINE_DEVICES=$(adb devices | grep offline)
    if [[ $OFFLINE_DEVICES ]]
    then
        sleep 2
        echo -e "\nDisconnecting $(echo "$OFFLINE_DEVICES" | wc -l) offline devices:" | tee -a "$LOGFILE"
        for DEVICE in $(adb devices | grep offline | sed 's/[[:space:]]+/:/g' | cut -d: -f1); do
        adb disconnect $DEVICE | tee -a "$LOGFILE"
        done
    fi
}

RSYNC_BACKUP() {
    set -euo pipefail
    trap 'flock -u 9' EXIT

    echo

    if [[ -z ${1:-} ]]; then
        echo "No IP Address detected" | tee -a "$LOGFILE"
        exit
    fi

    mkdir -p "$LOCAL_TMP" "$LOGDIR"

    exec 9> "$LOCKFILE"

    if ! flock -n 9 ; then
        echo "$(date +'%Y-%m-%d %H:%M:%S') - Another instance is running; exiting." | tee -a "$LOGFILE"
        exit 0
    fi

    MAX_TRIES=3
    TRY=0

    echo "$(date +'%Y-%m-%d %H:%M:%S') - Starting sync to $MY_PHONE_MODEL @$1" | tee -a "$LOGFILE"
    adb -s $1:5555 shell "cmd notification post 'Backups' '🔄 Backup process has begun...'"

    while [ $TRY -lt $MAX_TRIES ]; do
        RSYNC_OPTS="-az --partial --delay-updates --ignore-existing --bwlimit=3000 --compress-level=1"

        RSYNC_STATUS=$(rsync $RSYNC_OPTS -e "ssh -p $PORT" $USER_NAME@$1:$SOURCE "$LOCAL_TMP/" 2>&1 | tee -a "$LOGFILE")
        
        if  [[ $(echo $RSYNC_STATUS | grep -w -E "closed|Broken pipe") ]]; then
            (( TRY++ ))
            echo "$(date +'%Y-%m-%d %H:%M:%S') - rsync failed (attempt $TRY)" | tee -a "$LOGFILE"
            sleep $(( TRY * 30 ))
        else
            echo "$(date +'%Y-%m-%d %H:%M:%S') - rsync finished successfully" | tee -a "$LOGFILE"
            adb -s $1:5555 shell "cmd notification post 'Backups' '✓ Backup process has completed'"
            adb -s $1:5555 push "$LOGFILE" /sdcard/backup_logs | tee -a "$LOGFILE"
            break
        fi
    done
    if [ $TRY -eq $MAX_TRIES ]; then
        echo "$(date +'%Y-%m-%d %H:%M:%S') - Sync failed after $MAX_RETRIES attempts" | tee -a "$LOGFILE"
        flock -u 9
        RSYNC_FAILURE="YES"
        adb -s $1:5555 push "$LOGFILE" /sdcard/backup_logs | tee -a "$LOGFILE"
        adb -s $1:5555 shell "cmd notification post 'Backups' '✗ RSYNC backup has failed after $TRY tries.'"
        exit 2
    fi

    rsync -a --remove-source-files --info=progress2 "${LOCAL_TMP}/" "${DEST}/"

    find "${LOCAL_TMP}" -type d -empty -delete

    echo "$(date +'%Y-%m-%d %H:%M:%S') - Done" | tee -a "$LOGFILE"
    flock -u 9
    exit 0
}

ADB_BACKUP() {
    set -euo pipefail
    if [[ -z ${1:-} ]]; then
        echo "No IP Address detected for ADB BACKUP" | tee -a "$LOGFILE"
        exit
    fi

    echo "RSYNC FAILED MOVING TO ADB..." | tee -a "$LOGFILE"
    sleep 1

    if adb -s $1:5555 pull /sdcard/backups $DEST | tee -a "$LOGFILE"; then
        echo "$(date +'%Y-%m-%d %H:%M:%S') - ADB finished successfully" | tee -a "$LOGFILE"
        sleep 1
        adb -s $1:5555 push "$LOGFILE" /sdcard/backup_logs | tee -a "$LOGFILE"
    else
        echo "LAST RESORT FAILED, DEBUGGING NEEDED!" | tee -a "$LOGFILE"
        exit 2
    fi
}

if [[ $DEVICES -lt 1 ]]
then
    CONNECT_DEVICES
    
    TRIES=3
    MY_IP_ADDRESS=$(adb devices -l | grep -w "model:$MY_PHONE_MODEL" | sed 's/[[:space:]]/:/g' | cut -d: -f1)

    if [[ ! $MY_IP_ADDRESS ]]; then
        while [[ $TRIES -gt 0 ]]; do
            echo -e "Your device was not found. Retrying... ($TRIES attempts left)\n"
            CONNECT_DEVICES
            (( TRIES-- ))
            MY_IP_ADDRESS=$(adb devices -l | grep -w "model:$MY_PHONE_MODEL" | sed 's/[[:space:]]/:/g' | cut -d: -f1)
            if [[ ! -z $MY_IP_ADDRESS ]]; then
                break
            fi
            sleep 2
        done
    fi

    if [[ ! $MY_IP_ADDRESS ]]; then
        echo "Your phone could not be found"
        echo "Exiting..."
        sleep 1
        exit
    else
        RSYNC_BACKUP $MY_IP_ADDRESS
        if [[ $RSYNC_FAILURE == 'YES' ]]; then
            ADB_BACKUP $MY_IP_ADDRESS
        fi
    fi
else
    TRIES=3
    MY_IP_ADDRESS=$(adb devices -l | grep -w "model:$MY_PHONE_MODEL" | sed 's/[[:space:]]/:/g' | cut -d: -f1)

    if [[ ! $MY_IP_ADDRESS ]]; then
        while [[ $TRIES -gt 0 ]]; do
            echo -e "Your device was not found. Retrying... ($TRIES attempts left)\n"
            CONNECT_DEVICES
            (( TRIES-- ))
            MY_IP_ADDRESS=$(adb devices -l | grep -w "model:$MY_PHONE_MODEL" | sed 's/[[:space:]]/:/g' | cut -d: -f1)
            if [[ ! -z $MY_IP_ADDRESS ]]; then
                break
            fi
            sleep 2
        done
    fi

    if [[ ! $MY_IP_ADDRESS ]]; then
        echo "Your phone could not be found"
        echo "Exiting..."
        sleep 1
        exit
    else
        RSYNC_BACKUP $MY_IP_ADDRESS
        if [[ $RSYNC_FAILURE == 'YES' ]]; then
            ADB_BACKUP $MY_IP_ADDRESS
        fi
    fi
fi
