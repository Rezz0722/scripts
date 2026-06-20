#!/bin/bash
# version 3 14/06/2026
green='\033[0;32m'
cyan='\033[0;36m'
red='\033[0;31m'
yellow='\033[1;33m'
bold='\033[1m'
reset='\033[0m'

logfile="/tmp/fbackup.log"

log() {
    local msg="$1"
    local mode="$2"
    timestamp="$(date +"%Y-%m-%d %H:%M:%S") - $msg"
    if [[ "$mode" == "silent" ]]; then
        echo -e "$timestamp" >> "$logfile"
    else
        echo -e "$timestamp" | tee -a "$logfile"
    fi
}

# -------------------------------------------------------------------
# progress bar monitor
# args: target_path  label  estimated_bytes  stop_flag_file
# -------------------------------------------------------------------
monitor_progress() {
    local target_path="$1"
    local label="$2"
    local estimated_bytes="$3"
    local stop_flag="$4"

    local bar_width=40
    local spinner_chars='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    local spin_idx=0

    while [[ ! -f "$stop_flag" ]]; do
        if [[ -e "$target_path" ]]; then
            local current_bytes
            current_bytes=$(du -sb "$target_path" 2>/dev/null | awk '{print $1}')
            current_bytes=${current_bytes:-0}

            local size_human
            size_human=$(du -sh "$target_path" 2>/dev/null | awk '{print $1}')

            local spinner="${spinner_chars:$spin_idx:1}"
            spin_idx=$(( (spin_idx + 1) % ${#spinner_chars} ))

            if [[ "$estimated_bytes" -gt 0 ]]; then
                local pct=$(( current_bytes * 100 / estimated_bytes ))
                [[ $pct -gt 100 ]] && pct=100
                local filled=$(( pct * bar_width / 100 ))
                local empty=$(( bar_width - filled ))
                local bar=""
                for ((i=0; i<filled; i++)); do bar+="█"; done
                for ((i=0; i<empty; i++)); do bar+="░"; done
                printf "\r${cyan}%s${reset} ${yellow}%s${reset}  [${green}%s${reset}] %3d%%  ${bold}%s${reset}   " \
                    "$spinner" "$label" "$bar" "$pct" "$size_human"
            else
                printf "\r${cyan}%s${reset} ${yellow}%s${reset}  ${bold}%s${reset}   " \
                    "$spinner" "$label" "$size_human"
            fi
        fi
        sleep 0.3
    done

    # final print
    if [[ -e "$target_path" ]]; then
        local size_human
        size_human=$(du -sh "$target_path" 2>/dev/null | awk '{print $1}')
        if [[ "$estimated_bytes" -gt 0 ]]; then
            local bar=""
            for ((i=0; i<bar_width; i++)); do bar+="█"; done
            printf "\r${cyan}✔${reset} ${yellow}%s${reset}  [${green}%s${reset}] 100%%  ${bold}%s${reset}   \n" \
                "$label" "$bar" "$size_human"
        else
            printf "\r${cyan}✔${reset} ${yellow}%s${reset}  ${bold}%s${reset}   \n" \
                "$label" "$size_human"
        fi
    fi
}

# -------------------------------------------------------------------
# cPanel unified progress bar
# watches build_dir first, switches to archive_file seamlessly
# args: build_dir  archive_file  estimated_bytes  stop_flag_file
# -------------------------------------------------------------------
monitor_cpanel() {
    local build_dir="$1"
    local archive_file="$2"
    local estimated_bytes="$3"
    local stop_flag="$4"
    local label="Backup size"

    local bar_width=40
    local spinner_chars='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    local spin_idx=0

    # pkgacct builds build_dir/ AND archive_file simultaneously —
    # sum both to get the real total progress
    while [[ ! -f "$stop_flag" ]]; do
        local bytes_dir=0 bytes_arc=0 current_bytes size_human

        [[ -d "$build_dir" ]] && \
            bytes_dir=$(du -sb "$build_dir" 2>/dev/null | awk '{print $1}')
        [[ -f "$archive_file" ]] && \
            bytes_arc=$(du -sb "$archive_file" 2>/dev/null | awk '{print $1}')

        bytes_dir=${bytes_dir:-0}
        bytes_arc=${bytes_arc:-0}
        current_bytes=$(( bytes_dir + bytes_arc ))

        # nothing exists yet — wait
        if [[ "$current_bytes" -eq 0 ]]; then
            sleep 0.3
            continue
        fi

        # human-readable: prefer archive size when it exists, else dir
        if [[ "$bytes_arc" -gt 0 ]]; then
            size_human=$(du -sh "$archive_file" 2>/dev/null | awk '{print $1}')
        else
            size_human=$(du -sh "$build_dir" 2>/dev/null | awk '{print $1}')
        fi

        local spinner="${spinner_chars:$spin_idx:1}"
        spin_idx=$(( (spin_idx + 1) % ${#spinner_chars} ))

        local pct=0
        [[ "$estimated_bytes" -gt 0 ]] && pct=$(( current_bytes * 100 / estimated_bytes ))
        [[ $pct -gt 100 ]] && pct=100

        local filled=$(( pct * bar_width / 100 ))
        local empty=$(( bar_width - filled ))
        local bar=""
        for ((i=0; i<filled; i++)); do bar+="█"; done
        for ((i=0; i<empty; i++)); do bar+="░"; done

        printf "\r${cyan}%s${reset} ${yellow}%s${reset}  [${green}%s${reset}] %3d%%  ${bold}%s${reset}   " \
            "$spinner" "$label" "$bar" "$pct" "$size_human"

        sleep 0.3
    done

    # final line — show archive file if it exists, else build_dir
    local final_human final_bar=""
    if [[ -f "$archive_file" ]]; then
        final_human=$(du -sh "$archive_file" 2>/dev/null | awk '{print $1}')
    elif [[ -d "$build_dir" ]]; then
        final_human=$(du -sh "$build_dir" 2>/dev/null | awk '{print $1}')
    fi

    if [[ -n "$final_human" ]]; then
        for ((i=0; i<bar_width; i++)); do final_bar+="█"; done
        printf "\r${cyan}✔${reset} ${yellow}%s${reset}  [${green}%s${reset}] 100%%  ${bold}%s${reset}   \n" \
            "$label" "$final_bar" "$final_human"
    fi
}

stop_monitor() {
    local stop_flag="$1"
    local monitor_pid="$2"
    touch "$stop_flag"
    sleep 0.4
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
}

# -------------------------------------------------------------------

line="----------------------------------------------------------------------------------------"
sleep 2
echo -e "\n${green}${bold}*** Create Backup Link ***${reset}"
echo -en "${cyan}Enter username or domain:${reset} "
read input
log "input: $input" silent
echo -e "$line"
echo -e "${yellow}log file: $logfile ${reset}"

# ---- resolve username & panel ----
if [[ $input == *.* ]]; then
    if [[ -f /usr/local/directadmin/conf/directadmin.conf ]]; then
        username=$(grep -i "^$input:" /etc/virtual/domainowners | awk -F ': ' '{print $2}')
        panel="DirectAdmin"
    elif [[ -f /etc/trueuserdomains ]]; then
        username=$(grep -i "^$input:" /etc/trueuserdomains | awk -F ': ' '{print $2}')
        panel="cPanel"
    else
        echo -e "${red}❌ Unable to detect control panel.${reset}"
        log "Unable to detect control panel."
        echo -e "$line" >> "$logfile"
        exit 1
    fi
    if [[ -z "$username" ]]; then
        echo -e "${red}❌ Domain not found.${reset}"
        log "Domain not found."
        echo -e "$line" >> "$logfile"
        exit 1
    fi
    echo -e "${green}✅ Domain resolved to username:${reset} ${bold}$username${reset}"
else
    username=$input
    if [[ -x /usr/local/directadmin/directadmin ]]; then
        panel="DirectAdmin"
    elif [[ -x /scripts/pkgacct ]]; then
        panel="cPanel"
    else
        echo -e "${red}❌ Unable to detect control panel.${reset}"
        log "Unable to detect control panel."
        echo -e "$line" >> "$logfile"
        exit 1
    fi
fi

if [[ ! -d /home/$username ]]; then
    echo -e "${red}❌ User '${username}' does not exist. Aborting.${reset}"
    log "Username ${username} was not found in server."
    echo -e "$line" >> "$logfile"
    exit 1
fi

user_size=$(du -sh /home/$username 2>/dev/null | awk '{print $1}')
user_size_bytes=$(du -sb /home/$username 2>/dev/null | awk '{print $1}')

echo -e "${green}✅ User found. Starting backup...${reset}"

start_time=$(date +%s)
backup_start_epoch=$start_time

backup_file=""
status=0
last_step=""
stop_flag_da="/tmp/.monitor_stop_da_$$"
stop_flag_cp="/tmp/.monitor_stop_cp_$$"

# ===================================================================
if [[ "$panel" == "DirectAdmin" ]]; then
# ===================================================================
    echo -e "${bold}${cyan}Control Panel:${reset} DirectAdmin"
    log "$panel backup started for user '$username' (home size: $user_size)."
    echo -e "$line"

    # DA writes files into a temp dir first, then produces a .tar.gz —
    # watch both simultaneously, same approach as cPanel
    da_build_dir="/var/www/html/${username}"
    da_archive_file="/var/www/html/${username}.tar.gz"
    backup_log_tmp="/tmp/da_backup_${username}_$(date +%s).log"
    touch "$backup_log_tmp"

    monitor_cpanel "$da_build_dir" "$da_archive_file" "$user_size_bytes" "$stop_flag_da" &
    monitor_pid=$!

    /usr/local/directadmin/directadmin admin-backup \
        --destination=/var/www/html --user=$username > "$backup_log_tmp" 2>&1
    status=$?

    stop_monitor "$stop_flag_da" "$monitor_pid"

    log "********** Full DirectAdmin backup output **********" silent
    cat "$backup_log_tmp" >> "$logfile"
    rm -f "$backup_log_tmp"
    log "********** End DirectAdmin backup output **********" silent

    backup_file=$(find /var/www/html -maxdepth 1 -name "*${username}*" \
        -newer /proc/$$ 2>/dev/null | xargs ls -t 2>/dev/null | head -n1)
    [[ -z "$backup_file" ]] && \
        backup_file=$(find /var/www/html -maxdepth 1 -name "*${username}*" \
            2>/dev/null | xargs ls -t 2>/dev/null | head -n1)
    backup_file=$(basename "$backup_file")

    backup_path="/var/www/html/$backup_file"
    if [[ ! -f "$backup_path" ]]; then
        echo -e "${red}❌ Backup file not found.${reset}"
        log "ERROR: Backup file not found after backup process."
        echo -e "$line" >> "$logfile"
        exit 1
    fi

    backup_size_bytes=$(stat -c %s "$backup_path")
    if [[ $backup_size_bytes -lt 600 ]]; then
        echo -e "${red}❌ Backup seems corrupted or too small (${backup_size_bytes} bytes).${reset}"
        log "ERROR: Backup file too small (${backup_size_bytes} bytes), possible failure."
        echo -e "${yellow}Check /tmp/fbackup.log for more details.${reset}"
        echo -e "$line" >> "$logfile"
        exit 1
    fi

# ===================================================================
elif [[ "$panel" == "cPanel" ]]; then
# ===================================================================
    echo -e "${bold}${cyan}Control Panel:${reset} cPanel"
    log "$panel backup started for user '$username' (home size: $user_size)."
    echo -e "$line"

    build_dir="/var/www/html/cpmove-${username}"
    archive_file="/var/www/html/cpmove-${username}.tar.gz"

    # single unified progress bar: watches build_dir first, then archive_file
    monitor_cpanel "$build_dir" "$archive_file" "$user_size_bytes" "$stop_flag_cp" &
    monitor_pid=$!

    pkgacct_log="/tmp/pkgacct_${username}_$$.log"
    /scripts/pkgacct $username /var/www/html > "$pkgacct_log" 2>&1
    status=$?

    stop_monitor "$stop_flag_cp" "$monitor_pid"

    log "********** Full cPanel pkgacct output **********" silent
    cat "$pkgacct_log" >> "$logfile"
    rm -f "$pkgacct_log"
    log "********** End cPanel pkgacct output **********" silent

    # find backup file newer than script start
    backup_file=$(find /var/www/html -maxdepth 1 \
        \( -name "cpmove-${username}.tar.gz" -o -name "cpmove-${username}" \) \
        -newer /proc/$$ 2>/dev/null | head -n1)
    [[ -z "$backup_file" ]] && \
        backup_file=$(find /var/www/html -maxdepth 1 \
            \( -name "cpmove-${username}.tar.gz" -o -name "cpmove-${username}" \) \
            2>/dev/null | xargs ls -t 2>/dev/null | head -n1)
    backup_file=$(basename "$backup_file")

fi

# ===================================================================
# common post-backup checks
# ===================================================================

rm -f "$stop_flag_da" "$stop_flag_cp" 2>/dev/null

if [[ $status -ne 0 ]]; then
    echo -e "${red}❌ Backup failed with exit code $status.${reset}"
    log "ERROR: Backup failed with exit code $status."
    echo -e "$line" >> "$logfile"
    exit 1
fi

if [[ -z "$backup_file" || ! -f "/var/www/html/$backup_file" ]]; then
    echo -e "${red}❌ Backup file not found.${reset}"
    log "ERROR: Backup file not found after backup process."
    echo -e "$line" >> "$logfile"
    exit 1
fi

# size sanity check (both panels)
backup_size_bytes=$(stat -c %s "/var/www/html/$backup_file")
if [[ $backup_size_bytes -lt 600 ]]; then
    echo -e "${red}❌ Backup seems corrupted or too small (${backup_size_bytes} bytes).${reset}"
    log "ERROR: Backup file too small (${backup_size_bytes} bytes)."
    echo -e "$line" >> "$logfile"
    exit 1
fi

chmod 644 /var/www/html/$backup_file
chown root:root /var/www/html/$backup_file

end_time=$(date +%s)
duration=$((end_time - start_time))
hostname=$(cat /etc/hostname)

echo ""
log "Backup completed successfully. File: $backup_file"
log "Duration: ${duration} seconds."
echo -e "$line" >> "$logfile"

echo -e "${green}✅ Backup completed successfully.${reset}"
echo -e "$line"
echo -e "${bold}${cyan}Download link:${reset}\n${yellow}https://$hostname/$backup_file${reset}"
