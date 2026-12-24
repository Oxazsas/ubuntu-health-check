# shellcheck shell=bash
# -----------------------------------------------------------------------------
# 20-kernel.sh — kernel update health.
#
# Ubuntu installs each kernel as a separate, versioned package
# (linux-image-6.8.0-142-generic). New kernels only arrive because a
# *metapackage* (linux-generic, linux-image-generic-hwe-24.04, ...) depends
# on the latest one. If the only installed metapackage no longer exists in
# the repositories (typical after a release upgrade), the system silently
# stops receiving kernel updates while everything else keeps updating.
#
# Texts: lib/lang/*/20-kernel.lang (keys KRN-*, section.20-kernel).
# -----------------------------------------------------------------------------

section "$(t section.20-kernel)"

running="$(uname -r)"

# Installed versioned kernel images, oldest first.
mapfile -t kernel_images < <(dpkg-query -W -f='${db:Status-Status} ${Package}\n' 'linux-image-[0-9]*' 2>/dev/null \
                             | awk '$1=="installed"{print $2}' | sort -V)

# Installed kernel metapackages: linux-image-* names that do not start with a
# version number (linux-image-generic, linux-image-generic-hwe-22.04, ...).
mapfile -t kernel_metas < <(dpkg-query -W -f='${db:Status-Status} ${Package}\n' 'linux-image-*' 2>/dev/null \
                            | awk '$1=="installed" && $2 !~ /^linux-image-[0-9]/ && $2 !~ /[0-9]+\.[0-9]+\.[0-9]+-[0-9]+/ {print $2}')

if (( ${#kernel_images[@]} == 0 )); then
    finding INFO KRN-NONE "$(t KRN-NONE.info.title)"
    impact KRN-NONE.info.impact
else
    # ---- metapackage health ----------------------------------------------------
    meta_ok=()
    meta_dead=()
    for meta in "${kernel_metas[@]}"; do
        if pkg_in_repo "$meta"; then meta_ok+=("$meta"); else meta_dead+=("$meta"); fi
    done

    if (( ${#kernel_metas[@]} == 0 )); then
        finding CRITICAL KRN-META "$(t KRN-META.none.title)"
        impact KRN-META.none.impact
        action "apt-cache policy linux-generic" KRN-META.none.act.1
        action "sudo apt install --simulate linux-generic" KRN-META.none.act.2
        action "sudo apt install linux-generic" KRN-META.none.act.3
        caution KRN-META.none.caution
    elif (( ${#meta_ok[@]} == 0 )); then
        # A single obsolete metapackage is named in the proposed command,
        # several are left to the evidence.
        dead_cmd="<package>"
        (( ${#meta_dead[@]} == 1 )) && dead_cmd="$(safe_name "${meta_dead[0]}" "<package>")"
        finding CRITICAL KRN-META "$(t KRN-META.dead.title)"
        impact KRN-META.dead.impact packages="${meta_dead[*]}"
        action "apt-cache policy linux-generic" KRN-META.dead.act.1
        action "sudo apt install --simulate linux-generic" KRN-META.dead.act.2
        action "sudo apt install linux-generic" KRN-META.dead.act.3
        action "" KRN-META.dead.act.4
        action "sudo apt remove --simulate ${dead_cmd}" KRN-META.dead.act.5
        caution KRN-META.dead.caution
        evidence "$(t KRN-META.ev.1)" "$(printf '%s\n' "${meta_dead[@]}")"
    else
        finding OK KRN-META "$(t KRN-META.ok.title packages="${meta_ok[*]}")"
        if (( ${#meta_dead[@]} > 0 )); then
            dead_cmd="<package>"
            (( ${#meta_dead[@]} == 1 )) && dead_cmd="$(safe_name "${meta_dead[0]}" "<package>")"
            finding INFO KRN-META-LEFTOVER "$(t KRN-META-LEFTOVER.info.title packages="${meta_dead[*]}")"
            impact KRN-META-LEFTOVER.info.impact
            action "sudo apt remove --simulate ${dead_cmd}" KRN-META-LEFTOVER.info.act.1
            action "sudo apt remove ${dead_cmd}" KRN-META-LEFTOVER.info.act.2
            action "sudo apt autoremove --simulate" KRN-META-LEFTOVER.info.act.3
            caution KRN-META-LEFTOVER.info.caution
        fi
    fi

    # ---- running kernel vs installed / available -------------------------------
    latest_installed="${kernel_images[-1]#linux-image-}"
    newest="$(printf '%s\n%s\n' "$running" "$latest_installed" | sort -V | tail -n1)"
    if [[ "$running" == "$latest_installed" ]]; then
        finding OK KRN-RUNNING "$(t KRN-RUNNING.ok.title running="$running")"
    elif [[ "$newest" == "$latest_installed" ]]; then
        finding WARNING KRN-RUNNING "$(t KRN-RUNNING.old.title running="$running" latest="$latest_installed")"
        impact KRN-RUNNING.old.impact
        action "" KRN-RUNNING.old.act.1
        action "uname -r" KRN-RUNNING.old.act.2
        caution KRN-RUNNING.old.caution
    else
        finding INFO KRN-RUNNING "$(t KRN-RUNNING.foreign.title running="$running")"
        impact KRN-RUNNING.foreign.impact
        action "" KRN-RUNNING.foreign.act.1
    fi

    # Compare with what the repositories offer through the available metapackage.
    # A version like 6.8.0-142.142 maps to the kernel ABI 6.8.0-142.
    for meta in "${meta_ok[@]}"; do
        candidate="$(apt-cache "${APT_RO[@]}" policy "$meta" 2>/dev/null | awk '/Candidate:/{print $2; exit}')"
        cand_abi="$(printf '%s' "$candidate" | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+-[0-9]+)\..*/\1/')"
        if [[ "$cand_abi" =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ && "$latest_installed" != "$cand_abi"* ]]; then
            meta_cmd="$(safe_name "$meta" "<package>")"
            finding WARNING KRN-PENDING "$(t KRN-PENDING.warn.title version="$cand_abi")"
            impact KRN-PENDING.warn.impact package="$meta"
            action "apt list --upgradable" KRN-PENDING.warn.act.1
            action "apt-cache policy ${meta_cmd}" KRN-PENDING.warn.act.2
            apt_simulate_upgrade
            if grep -qxF -- "$meta" <<<"$APT_SIM_KEPT"; then
                action "apt full-upgrade --simulate" APT-UPGRADES.kept.act.1
                action "sudo apt full-upgrade" APT-UPGRADES.kept.act.2
                caution APT-UPGRADES.kept.caution
            else
                action "sudo apt upgrade" KRN-PENDING.warn.act.3
            fi
            caution KRN-PENDING.warn.caution
        fi
    done

    # ---- number of kernels kept -------------------------------------------------
    if (( ${#kernel_images[@]} > OLD_KERNELS_WARN )); then
        finding INFO KRN-OLD "$(t KRN-OLD.info.title n="${#kernel_images[@]}")"
        impact KRN-OLD.info.impact
        action "df -h /boot" KRN-OLD.info.act.1
        action "sudo apt autoremove --simulate" KRN-OLD.info.act.2
        action "sudo apt autoremove" KRN-OLD.info.act.3
        caution KRN-OLD.info.caution
        evidence "$(t KRN-OLD.ev.1)" "$(printf '%s\n' "${kernel_images[@]}")"
    fi

    # ---- out-of-tree drivers (packaged modules and DKMS) -------------------------
    # Drivers that are not part of the kernel (NVIDIA, some Wi-Fi or camera
    # drivers) come either as packages built for one kernel,
    # linux-modules-<driver>-<kernel> (linux-modules-nvidia-580-open-6.8.0-45-generic),
    # or are built locally by DKMS. A kernel lacks a driver when another
    # installed kernel has it. Drivers are compared by family (the name up to
    # its first number: "nvidia" for nvidia-580-open), so that a change of
    # driver series between two kernels is not reported. The running kernel
    # and the newest one (started by default at the next boot) matter; an
    # older kernel is only a fallback.
    km_kernels=()
    for img in "${kernel_images[@]}"; do km_kernels+=("${img#linux-image-}"); done
    declare -A km_has=() km_pkg=()   # km_has[family/kernel]=1, km_pkg[family]=one package name (pattern)
    km_families=""
    while read -r pkg; do
        [[ "$pkg" =~ ^linux-modules-(.+)-([0-9]+\.[0-9]+\.[0-9]+-[0-9]+-[a-z0-9]+([-+][a-z0-9]+)*)$ ]] || continue
        flavour="${BASH_REMATCH[1]}"; kver="${BASH_REMATCH[2]}"
        [[ "$flavour" == extra || "$flavour" =~ ^[0-9] ]] && continue
        fam="${flavour%%-[0-9]*}"
        km_has[$fam/$kver]=1
        km_pkg[$fam]="$flavour"
        [[ " $km_families " == *" $fam "* ]] || km_families+="$fam "
    done < <(dpkg-query -W -f='${db:Status-Status} ${Package}\n' 'linux-modules-*' 2>/dev/null | awk '$1=="installed"{print $2}')
    declare -A km_dkms=()            # km_dkms[module/kernel]=1 when installed for that kernel
    if have dkms; then
        while IFS= read -r l; do
            # "nvidia/580.95.05, 6.8.0-45-generic, x86_64: installed"
            [[ "$l" =~ ^([^/,:[:space:]]+)/[^,]+,\ ([^,]+),\ [^:]+:\ (installed|built) ]] || continue
            mod="dkms:${BASH_REMATCH[1]}"
            km_has[$mod/${BASH_REMATCH[2]}]=1
            [[ "${BASH_REMATCH[3]}" == installed ]] && km_dkms[$mod/${BASH_REMATCH[2]}]=1
            [[ " $km_families " == *" $mod "* ]] || km_families+="$mod "
        done < <(run dkms status)
    fi
    km_warn=""; km_info=""; km_lines=""; km_present=""
    km_pkgs=(); km_warn_pkgs=(); km_warn_fams=""; km_warn_dkms=0
    for fam in $km_families; do
        km_with=""; km_without=()
        for k in "${km_kernels[@]}"; do
            if [[ "$fam" == dkms:* ]]; then
                [[ -n "${km_dkms[$fam/$k]:-}" ]] && km_with+="$k " || km_without+=("$k")
            else
                [[ -n "${km_has[$fam/$k]:-}" ]] && km_with+="$k " || km_without+=("$k")
            fi
        done
        [[ -n "$km_with" ]] || continue
        km_present+="${km_present:+, }${fam#dkms:}"
        for k in "${km_without[@]}"; do
            if [[ "$fam" == dkms:* ]]; then
                km_lines+="$(t KRN-MODULES.ev.dkms kernel="$k" module="${fam#dkms:}" with="${km_with% }")"$'\n'
            else
                km_lines+="$(t KRN-MODULES.ev.pkg kernel="$k" driver="$fam" with="${km_with% }" package="linux-modules-${km_pkg[$fam]}-${k}")"$'\n'
                km_pkgs+=("linux-modules-${km_pkg[$fam]}-${k}")
            fi
            if [[ "$k" == "$running" || "$k" == "$latest_installed" ]]; then
                [[ " $km_warn " == *" $k "* ]] || km_warn+="$k "
                if [[ "$fam" == dkms:* ]]; then
                    km_warn_dkms=1
                else
                    km_warn_pkgs+=("linux-modules-${km_pkg[$fam]}-${k}")
                    km_warn_fams+="$fam "
                fi
            else
                [[ " $km_info " == *" $k "* ]] || km_info+="$k "
            fi
        done
    done
    km_warn="${km_warn% }"; km_info="${km_info% }"
    # The proposed commands name the missing packages: for a warning, only
    # those of the running and newest kernels (an old kernel's package is often
    # no longer offered, and would make the whole command fail).
    [[ -n "$km_warn" ]] && km_pkgs=("${km_warn_pkgs[@]}")
    km_cmd=""; km_offered=1
    for pkg in "${km_pkgs[@]}"; do
        km_cmd+="${km_cmd:+ }$(safe_name "$pkg" "<package>")"
        [[ -z "$km_warn" ]] || pkg_in_repo "$pkg" || km_offered=0
    done
    [[ "$km_cmd" == *"<package>"* ]] && km_offered=0
    # The driver of a new kernel is brought by a metapackage
    # (linux-modules-nvidia-595-open-generic-hwe-26.04). When that one is kept
    # back, only full-upgrade installs the driver with what it needs.
    km_kept=0
    if [[ -n "$km_warn_fams" ]]; then
        apt_simulate_upgrade
        for fam in $km_warn_fams; do
            [[ $'\n'"$APT_SIM_KEPT" == *$'\n'"linux-modules-${fam}-"* ]] && km_kept=1
        done
    fi
    if [[ -n "$km_warn" ]]; then
        # The newest kernel, not running yet, lacks a driver: restarting is what
        # triggers the problem, so this comes before the advice to restart. (When
        # only the running kernel lacks it, restarting is the way out.)
        km_next=0
        [[ "$running" != "$latest_installed" && "$newest" == "$latest_installed" \
           && " $km_warn " == *" $latest_installed "* ]] && km_next=1
        if (( km_next )); then
            finding WARNING KRN-MODULES "$(t KRN-MODULES.next.title kernel="$latest_installed")"
        else
            finding WARNING KRN-MODULES "$(t KRN-MODULES.warn.title kernels="${km_warn// /, }")"
        fi
        impact KRN-MODULES.warn.impact
        action "apt list --installed 'linux-modules-*'" KRN-MODULES.act.list
        have dkms && action "dkms status" KRN-MODULES.act.dkms
        if (( km_kept )); then
            action "apt full-upgrade --simulate" KRN-MODULES.kept.act.1 packages="$km_cmd"
            action "sudo apt full-upgrade" APT-UPGRADES.kept.act.2
            caution APT-UPGRADES.kept.caution
        elif (( ${#km_pkgs[@]} > 0 )); then
            action "sudo apt install --simulate ${km_cmd}" KRN-MODULES.act.simulate
            (( km_offered )) && action "sudo apt install ${km_cmd}" KRN-MODULES.warn.act.install
        fi
        (( km_warn_dkms )) && action "" KRN-MODULES.warn.act.headers
        caution KRN-MODULES.warn.caution
        if (( km_next )) && [[ "$LAST_FINDING_IGNORED" == 0 ]]; then
            plan_first KRN-MODULES
            for id in SYS-REBOOT KRN-RUNNING; do
                prior_caution "$id" "$(t KRN-MODULES.next.hold kernel="$latest_installed")"
            done
        fi
    elif [[ -n "$km_info" ]]; then
        finding INFO KRN-MODULES "$(t KRN-MODULES.info.title kernels="${km_info// /, }")"
        impact KRN-MODULES.info.impact
        action "apt list --installed 'linux-modules-*'" KRN-MODULES.act.list
        (( ${#km_pkgs[@]} > 0 )) && action "sudo apt install --simulate ${km_cmd}" KRN-MODULES.act.simulate
    elif [[ -n "$km_present" ]]; then
        finding OK KRN-MODULES "$(t KRN-MODULES.ok.title drivers="$km_present")"
    fi
    evidence "$(t KRN-MODULES.ev.1)" "${km_lines%$'\n'}"
fi
