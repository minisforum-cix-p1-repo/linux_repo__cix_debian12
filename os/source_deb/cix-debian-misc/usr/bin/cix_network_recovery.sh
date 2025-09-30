#!/bin/bash

# Ensure script runs with root privileges
if [ "$(id -u)" -ne 0 ]; then
    echo "Error: This script must be executed with root privileges" >&2
    exit 1
fi

# Configuration
SETBIT_INTERVAL=0.1  # Seconds between setbit
RESCAN_INTERVAL=0.8  # Seconds after rescan
REMOVE_PCI_INTERVAL=0.3  # Seconds after remove pci
MONITOR_INTERVAL=1  # Seconds between checks
RESET_COOLDOWN=2    # Seconds after reset before resuming monitoring
REGISTER_ADDR="0x1600400c"
PCI_DEVICES=(
    "/sys/bus/pci/devices/0000:01:00.0"
    "/sys/bus/pci/devices/0000:31:00.0"
)
NETWORK_DRIVERS=("r8127" "r8126")
INTERFACES=("eth0" "eth1")  # Interfaces to monitor
HAD_LINK_UP_0=false
HAD_LINK_UP_1=false
NEED_RECOVERY_0=false
NEED_RECOVERY_1=false
RETRIES_INTERVAL=0.5
TIMEOUT=5
POWERDOWN_INTERVAL=1
devmem="/usr/share/cix/bin/devmem"

LOG_FILE="/var/log/cix-network-recovery.log"

# Function: Log messages with timestamp
log() {
    local message="$1"
    local timestamp=$(date +"%Y-%m-%d %T")
    echo "[$timestamp] $message" | tee -a "$LOG_FILE"
}

# Function: Check if interface exists
interface_exists() {
    local iface=$1
    ip link show "$iface" >/dev/null 2>&1
}

# Function: Check interface link status
is_link_up() {
    local iface=$1
    ip link show "$iface" | grep -q "state UP"
}

# Function: Get gateway for interface
get_gateway() {
    local iface=$1
    ip route show dev "$iface" | awk '/default/ {print $3}'
}

# Function: Ping gateway
ping_gateway() {
    local gateway=$1
    ping -c 1 -W 1 "$gateway" >/dev/null 2>&1
    return $?
}

# Function: Set bit in value
set_bit() {
    local value=$1
    local bit=$2
    local mask=$((1 << bit))
    echo $((value | mask))
}

# Function: Clear bit in value
clear_bit() {
    local value=$1
    local bit=$2
    local mask=$((1 << bit))
    echo $((value & ~mask))
}

# Function: Unload network drivers
unload_drivers() {
    log "=== Unloading network drivers ==="
    local driver_unloaded=false
    
    for driver in "${NETWORK_DRIVERS[@]}"; do
        if lsmod | grep -q "$driver"; then
            log "Unloading $driver driver..."
            rmmod "$driver" || { log "Failed to unload $driver driver"; return 1; }
            driver_unloaded=true
            DRIVER="$driver"
        fi
    done
    
    if ! $driver_unloaded; then
        log "Warning: No network drivers were loaded"
    fi
}

# Function: Remove PCI devices
remove_pci_devices() {
    log "=== Removing PCI devices ==="
    
    for device in "${PCI_DEVICES[@]}"; do
        if [ -d "$device" ]; then
            log "Removing device: $device"
            echo 1 > "$device/remove" || { log "Failed to remove PCI device"; return 1; }
        else
            log "Warning: Device $device not found"
        fi
    done
    
    # Allow time for device removal
    sleep $REMOVE_PCI_INTERVAL
}

# Function: Perform register bit operations
perform_register_operations() {
    log "=== Performing register operations ==="

    # Process bits 29 and 30
    log "Processing bits 29 and 30:"
    # Read current value
    current_value=$($devmem $REGISTER_ADDR 32)
    echo "Current register value: 0x$(printf '%08x' $current_value)"
    
    # Clear bits 29 and 30
    value=$current_value
    value=$(clear_bit $value 29)
    value=$(clear_bit $value 30)
    echo "Value after clearing bits 29 and 30: 0x$(printf '%08x' $value)"

    $devmem $REGISTER_ADDR 32 $value
    sleep $POWERDOWN_INTERVAL
    
    # Set bits 29 and 30
    value=$(set_bit $value 29)
    value=$(set_bit $value 30)
    echo "Value after setting bits 29 and 30: 0x$(printf '%08x' $value)"

    $devmem $REGISTER_ADDR 32 $value
    sleep $SETBIT_INTERVAL

    # Read initial register value
    initial_value=$($devmem $REGISTER_ADDR 32)
    echo "Initial register value: 0x$(printf '%08x' $initial_value)"
    
    # Process bits 2 and 5
    log "Processing bits 2 and 5:"
    # Clear bits 2 and 5
    value=$initial_value
    value=$(clear_bit $value 2)
    value=$(clear_bit $value 5)
    echo "Value after clearing bits 2 and 5: 0x$(printf '%08x' $value)"

    $devmem $REGISTER_ADDR 32 $value
    sleep $SETBIT_INTERVAL
    
    # Set bits 2 and 5
    value=$(set_bit $value 2)
    value=$(set_bit $value 5)
    echo "Value after setting bits 2 and 5: 0x$(printf '%08x' $value)"
    
    $devmem $REGISTER_ADDR 32 $value
    sleep $SETBIT_INTERVAL
    
    # Read final value
    final_value=$($devmem $REGISTER_ADDR 32)
    echo "Final register value: 0x$(printf '%08x' $final_value)"
}

# Function: Rescan PCI bus
rescan_pci_bus() {
    log "=== Rescanning PCI bus ==="
    echo 1 > /sys/bus/pci/rescan || { log "Failed to rescan PCI bus"; return 1; }
    log "PCI bus rescan completed successfully"
    
    # Allow time for devices to reappear
    sleep $RESCAN_INTERVAL
}

# Function: Reload network drivers
reload_drivers() {
    log "=== Reloading network drivers ==="
    if [ -n "$DRIVER" ]; then
        log "Loading $DRIVER driver..."
        modprobe "$DRIVER" || { log "Failed to load $DRIVER driver"; return 1; }
        log "$DRIVER driver loaded successfully"
    else
        log "No driver to reload (no driver was unloaded initially)"
    fi
}

# Function: Perform hardware reset
perform_hardware_reset() {
    log "=== Initiating hardware reset procedure ==="
    start_time=$(date +%s)
    
    unload_drivers || return 1
    remove_pci_devices || return 1
    perform_register_operations || return 1
    rescan_pci_bus || return 1
    reload_drivers || return 1
    
    end_time=$(date +%s)
    duration=$((end_time - start_time))
    
    log "Hardware reset completed in $duration seconds"
    return 0
}

# Check link status for all interfaces within timeout
check_interfaces_within_timeout() {
    local end_time=$(( $(date +%s%N) + TIMEOUT * 1000000000 ))
    local any_link_up=0
    
    while [[ $(date +%s%N) -lt $end_time ]]; do
        # Check each interface
        if $NEED_RECOVERY_0; then
            if is_link_up eth0; then
                log "eth0 link up after reset!"
                HAD_LINK_UP_0=true
                NEED_RECOVERY_0=false;
            fi
        fi

        if $NEED_RECOVERY_1; then
            if is_link_up eth1; then
                log "eth1 link up after reset!"
                HAD_LINK_UP_1=true
                NEED_RECOVERY_1=false;
            fi
        fi

        if ! $NEED_RECOVERY_0 && ! $NEED_RECOVERY_1; then
            return 0
        fi
        
        # Wait before next check
        sleep $RETRIES_INTERVAL
    done
    
    log "No link detected on any interface after $TIMEOUT seconds"
    return 1
}

recovery_network() {
    local retry_count=0
    local success=0

    log "===== Starting Ethernet Link Recovery ====="

    while true; do
        ((retry_count++))
        log "--- Attempt #$retry_count ---"
        
        # Perform hardware reset
        # /usr/bin/reset_network.sh
        perform_hardware_reset
        
        # Check link status
        if check_interfaces_within_timeout; then
            log "All interface is link UP after reset, recovery successful!"
            break
        fi

    done
}

# Function: Monitor network health
monitor_network_linkup() {
    # Find all ethernet interfaces
    interfaces=$(ip link show | awk -F': ' '/^[0-9]+: eth/ {print $2}')
    
    if [ -z "$interfaces" ]; then
        log "No ethernet interfaces found"
        return 1
    fi
    
    local recovery_needed=false
    
    # Check each interface
    for iface in $interfaces; do
        # Verify interface exists
        if ! interface_exists "$iface"; then
            log "Interface $iface does not exist"
            continue
        fi
        
        # Check link status
        if is_link_up "$iface"; then
            log "Interface $iface: Link UP"
            
            # Get gateway
            gateway=$(get_gateway "$iface")
            
            if [ -z "$gateway" ]; then
                log "Interface $iface: No gateway configured"
                continue
            fi
            
            log "Interface $iface: Gateway $gateway"
            
            # Ping gateway
            if ping_gateway "$gateway"; then
                log "Interface $iface: Ping to gateway successful"
            else
                log "Interface $iface: ERROR - Ping to gateway failed"
                recovery_needed=true
            fi
        else
            log "Interface $iface: Link DOWN"
        fi
    done
    
    # Determine if recovery is needed
    if $recovery_needed; then
        log "=== Network issues detected ==="
        log "Initiating hardware reset procedure by link up..."
        if recovery_network; then
            # Return special code to indicate reset was performed
            return 2
        else
            log "Hardware reset failed"
            return 1
        fi
    fi
    
    return 0
}

# Check if any interface is up
any_interface_up() {
    for iface in "${INTERFACES[@]}"; do
        if is_link_up "$iface"; then
            return 0
        fi
    done
    return 1
}

# Check if all interfaces are down
all_interfaces_down() {
    for iface in "${INTERFACES[@]}"; do
        if is_link_up "$iface"; then
            return 1
        fi
    done
    return 0
}

# Main monitoring function
monitor_network_linkdonw() {
    if ! $HAD_LINK_UP_0; then
        # Phase 1: Detect initial link up eth0
        if is_link_up eth0; then
            log "Link up eth0."
            HAD_LINK_UP_0=true
        fi
    else
        # Phase 2: Watch for total failure
        if ! is_link_up eth0; then
            log "Link down eth0."
            NEED_RECOVERY_0=true
            HAD_LINK_UP_0=false  # Reset state
        fi
    fi

    if ! $HAD_LINK_UP_1; then
        # Phase 1: Detect initial link up eth1
        if is_link_up eth1; then
            log "Link up eth1."
            HAD_LINK_UP_1=true
        fi
    else
        # Phase 2: Watch for total failure
        if ! is_link_up eth1; then
            log "Link down eth1."
            NEED_RECOVERY_1=true
            HAD_LINK_UP_1=false  # Reset state
        fi
    fi

    # Determine if recovery is needed
    if $NEED_RECOVERY_0 || $NEED_RECOVERY_1; then
        log "=== Network issues detected ==="
        log "Initiating hardware reset procedure by link down..."
        if recovery_network; then
            # Return special code to indicate reset was performed
            return 2
        else
            log "Hardware reset failed"
            return 1
        fi
    fi
    return 0
}

# Main monitoring loop
main() {
    # Initialize log file
    echo "===== Network Health Monitor Log =====" > "$LOG_FILE"
    echo "Started at: $(date)" >> "$LOG_FILE"

    log "=== Starting Network Health Monitor ==="
    log "Monitoring interval: ${MONITOR_INTERVAL}s"
    log "Reset cooldown: ${RESET_COOLDOWN}s"
    log "Log file: $LOG_FILE"
    
    # Create log directory if needed
    mkdir -p "$(dirname "$LOG_FILE")"
    
    # Continuous monitoring loop
    while true; do
        # Run network check
        monitor_network_linkdonw
        status1=$?
        
        # Handle results
        case $status1 in
            0)  # All good
                log "Network status1: OK"
                ;;
            1)  # Error during monitoring
                log "Error during network monitoring link down"
                ;;
            2)  # Reset performed
                log "Reset performed by link donw, entering cooldown period"
                sleep $RESET_COOLDOWN
                ;;
        esac
        # Wait for next check
        sleep $MONITOR_INTERVAL
    done
}

# Execute main function
main
