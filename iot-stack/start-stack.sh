#!/bin/bash

# iot-stack/start-stack.sh

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}=== IoT Stack Manager ===${NC}"

log() { echo -e "${GREEN}[$(date +'%H:%M:%S')] $1${NC}"; }
error() { echo -e "${RED}[$(date +'%H:%M:%S')] BŁĄD: $1${NC}"; }
warn() { echo -e "${YELLOW}[$(date +'%H:%M:%S')] $1${NC}"; }

# Sprawdź Docker
if ! command -v docker &> /dev/null; then
    error "Docker nie jest zainstalowany"
    exit 1
fi

if ! command -v docker-compose &> /dev/null; then
    error "docker-compose nie jest zainstalowany"
    exit 1
fi

# Funkcja do sprawdzania i zwalniania portów
check_ports() {
    log "Sprawdzanie wolnych portów..."
    
    local ports=("1883" "9001" "1880" "8086" "3000")
    local busy_ports=()
    
    for port in "${ports[@]}"; do
        # Sprawdź na różne sposoby czy port jest zajęty
        local is_busy=false
        
        # Metoda 1: ss
        if ss -tulpn 2>/dev/null | grep -q ":${port} "; then
            is_busy=true
        # Metoda 2: netstat (dla starszych systemów)
        elif netstat -tulpn 2>/dev/null | grep -q ":${port} "; then
            is_busy=true
        # Metoda 3: lsof
        elif lsof -i :${port} 2>/dev/null | grep -q "LISTEN"; then
            is_busy=true
        fi
        
        if [ "$is_busy" = true ]; then
            busy_ports+=("$port")
            warn "Port $port jest zajęty"
            find_process_using_port $port
        else
            log "✓ Port $port jest wolny"
        fi
    done
    
    if [ ${#busy_ports[@]} -gt 0 ]; then
        echo -e "\n${YELLOW}Zajęte porty: ${busy_ports[*]}${NC}"
        read -p "Czy chcesz spróbować zwolnić te porty? (y/N): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            for port in "${busy_ports[@]}"; do
                free_port $port
            done
            # Sprawdź ponownie po czyszczeniu
            check_ports_quick
        else
            error "Nie można uruchomić stacka - porty zajęte"
            exit 1
        fi
    else
        log "✓ Wszystkie porty są wolne"
    fi
}

# Funkcja do szybkiego sprawdzenia portów po czyszczeniu
check_ports_quick() {
    log "Szybkie sprawdzenie portów po czyszczeniu..."
    local ports=("1883" "9001" "1880" "8086" "3000")
    for port in "${ports[@]}"; do
        if ss -tulpn 2>/dev/null | grep -q ":${port} "; then
            warn "Port $port nadal zajęty"
        else
            log "✓ Port $port wolny"
        fi
    done
}

# Funkcja znajdowania procesu używającego portu
find_process_using_port() {
    local port=$1
    log "  Szukam procesu używającego portu $port..."
    
    # Metoda 1: ss
    local pid=$(ss -tulpn 2>/dev/null | grep ":${port} " | awk '{print $7}' | cut -d= -f2 | cut -d, -f1 | head -1)
    
    # Metoda 2: netstat
    if [ -z "$pid" ]; then
        pid=$(netstat -tulpn 2>/dev/null | grep ":${port} " | awk '{print $7}' | cut -d/ -f1 | head -1)
    fi
    
    # Metoda 3: lsof
    if [ -z "$pid" ]; then
        pid=$(lsof -ti:${port} 2>/dev/null | head -1)
    fi
    
    if [ -n "$pid" ]; then
        local process=$(ps -p $pid -o comm= 2>/dev/null || echo "unknown")
        local cmdline=$(ps -p $pid -o cmd= 2>/dev/null || echo "unknown")
        warn "  Znaleziono proces: $process (PID: $pid)"
        log "  Pełna komenda: $cmdline"
        
        # Sprawdź czy to Docker
        if [[ "$cmdline" == *"docker"* ]] || [[ "$process" == "docker"* ]] || [[ "$cmdline" == *"dockerd"* ]]; then
            log "  To kontener Docker"
            find_docker_container_using_port $port
        fi
    else
        # Sprawdź czy to może być Docker który nie pokazuje PID
        find_docker_container_using_port $port
        if [ $? -ne 0 ]; then
            warn "  Nie znaleziono procesu - może to być zombie proces Docker"
        fi
    fi
}

# Funkcja znajdowania kontenera Docker używającego portu
find_docker_container_using_port() {
    local port=$1
    log "  Szukam kontenera Docker używającego portu $port..."
    
    # Sprawdź działające kontenery
    local container=$(docker ps --format "table {{.Names}}\t{{.Ports}}" 2>/dev/null | grep ":${port}->" | awk '{print $1}' | head -1)
    
    # Sprawdź wszystkie kontenery (również zatrzymane)
    if [ -z "$container" ]; then
        container=$(docker ps -a --format "table {{.Names}}\t{{.Ports}}" 2>/dev/null | grep ":${port}->" | awk '{print $1}' | head -1)
    fi
    
    if [ -n "$container" ]; then
        local status=$(docker inspect --format='{{.State.Status}}' $container 2>/dev/null || echo "unknown")
        warn "  Znaleziono kontener: $container (status: $status)"
        
        if [ "$status" == "running" ]; then
            log "  Kontener działa - zatrzymywanie..."
            docker stop $container 2>/dev/null && docker rm $container 2>/dev/null && log "  ✓ Kontener usunięty" || error "  Nie udało się usunąć kontenera"
        else
            log "  Kontener nie działa - usuwanie..."
            docker rm $container 2>/dev/null && log "  ✓ Kontener usunięty" || error "  Nie udało się usunąć kontenera"
        fi
        return 0
    else
        warn "  Nie znaleziono kontenera Docker używającego portu $port"
        return 1
    fi
}

# Funkcja do zwalniania portu
free_port() {
    local port=$1
    log "Próbuję zwolnić port $port..."
    
    # Najpierw spróbuj znaleźć i usunąć kontener Docker
    if find_docker_container_using_port $port; then
        return
    fi
    
    # Jeśli nie znaleziono kontenera, szukaj procesu
    local pid=""
    
    # Różne metody znajdowania PID
    pid=$(ss -tulpn 2>/dev/null | grep ":${port} " | awk '{print $7}' | cut -d= -f2 | cut -d, -f1 | head -1)
    [ -z "$pid" ] && pid=$(netstat -tulpn 2>/dev/null | grep ":${port} " | awk '{print $7}' | cut -d/ -f1 | head -1)
    [ -z "$pid" ] && pid=$(lsof -ti:${port} 2>/dev/null | head -1)
    
    if [ -n "$pid" ] && [ "$pid" != "-" ]; then
        local process=$(ps -p $pid -o comm= 2>/dev/null || echo "unknown")
        local cmdline=$(ps -p $pid -o cmd= 2>/dev/null || echo "unknown")
        warn "  Znaleziono proces: $process (PID: $pid)"
        
        # Sprawdź czy to bezpieczny proces do zabicia
        local safe_to_kill=true
        local system_processes=("systemd" "init" "kernel" "dockerd" "containerd")
        
        for sys_proc in "${system_processes[@]}"; do
            if [[ "$process" == *"$sys_proc"* ]] || [[ "$cmdline" == *"$sys_proc"* ]]; then
                error "  To proces systemowy - NIE zabijam!"
                safe_to_kill=false
                break
            fi
        done
        
        if [ "$safe_to_kill" = true ]; then
            read -p "  Czy zatrzymać proces $process (PID: $pid)? (y/N): " -n 1 -r
            echo
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                kill -9 $pid 2>/dev/null && log "  ✓ Proces zatrzymany" || error "  Nie udało się zatrzymać procesu"
            else
                warn "  Pomijam proces $pid"
            fi
        fi
    else
        # Ostatnia próba - użyj fuser
        if command -v fuser &> /dev/null; then
            log "  Próba z fuser..."
            fuser -k ${port}/tcp 2>/dev/null && log "  ✓ Port zwolniony przez fuser" || error "  fuser nie zadziałał"
        else
            error "  Nie znaleziono procesu używającego portu $port"
            warn "  Możliwe rozwiązania:"
            warn "  1. Uruchom z sudo: sudo ./start-stack.sh check-ports"
            warn "  2. Użyj innych portów w docker-compose.yml"
            warn "  3. Zrestartuj Dockera: sudo systemctl restart docker"
        fi
    fi
}

# Funkcja czyszczenia wszystkich kontenerów i sieci
cleanup_containers_and_network() {
    log "Czyszczenie kontenerów i sieci..."
    
    # Zatrzymaj WSZYSTKIE kontenery Dockera (ostrożnie!)
    read -p "Czy chcesz zatrzymać WSZYSTKIE kontenery Docker? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        log "Zatrzymywanie wszystkich kontenerów..."
        docker stop $(docker ps -aq) 2>/dev/null || true
        docker rm $(docker ps -aq) 2>/dev/null || true
    else
        # Tylko nasze kontenery
        docker-compose down 2>/dev/null || true
    fi
    
    # Odczekaj chwilę
    sleep 3
    
    # Spróbuj usunąć sieć jeśli istnieje
    if docker network ls | grep -q iotnet; then
        log "Usuwanie sieci iotnet..."
        docker network rm iotnet 2>/dev/null && log "✓ Sieć iotnet usunięta" || {
            warn "Nie udało się usunąć sieci iotnet - pomijam"
        }
    fi
    
    # Wyczyść nieużywane zasoby Dockera
    log "Czyszczenie nieużywanych zasobów Docker..."
    docker network prune -f 2>/dev/null || true
}

# Funkcja sprawdzania statusu
check_status() {
    log "Sprawdzanie statusu kontenerów..."
    
    local running_containers=$(docker-compose ps --services --filter "status=running" 2>/dev/null)
    local all_containers=$(docker-compose ps --services 2>/dev/null)
    
    echo -e "\n${YELLOW}=== STATUS KONTENERÓW ===${NC}"
    
    if [ -z "$all_containers" ]; then
        warn "Brak kontenerów stacka IoT"
        echo -e "\n${YELLOW}Aby uruchomić stack użyj:${NC}"
        echo "  ./start-stack.sh up"
        return
    fi
    
    docker-compose ps 2>/dev/null || {
        error "Błąd docker-compose - sprawdź plik docker-compose.yml"
        return
    }
    
    # Reszta funkcji bez zmian...
    # ... (zachowaj poprzednią implementację check_status)
}

# Pozostałe funkcje bez zmian...
# ... (setup_network, check_yaml, create_structure, create_configs)

# Główna logika
case "${1:-up}" in
    "up"|"start")
        log "Uruchamianie IoT Stack..."
        check_ports
        check_yaml
        cleanup_containers_and_network
        setup_network
        create_structure
        create_configs
        
        log "Uruchamianie nowych kontenerów..."
        if docker-compose up -d; then
            log "Oczekiwanie na inicjalizację (30s)..."
            sleep 30
            check_status
        else
            error "Błąd podczas uruchamiania kontenerów!"
            exit 1
        fi
        ;;
        
    "check-ports")
        check_ports
        ;;
        
    "nuke")
        log "💥 RADYKALNE CZYSZCZENIE - Zatrzymanie WSZYSTKIEGO w Dockerze!"
        docker stop $(docker ps -aq) 2>/dev/null || true
        docker rm $(docker ps -aq) 2>/dev/null || true
        docker network prune -f
        docker system prune -af
        log "✓ Wszystko wyczyszczone"
        ;;
        
    # ... pozostałe przypadki
    *)
        echo -e "${YELLOW}Użycie:${NC}"
        echo -e "  ./start-stack.sh up|start      - Uruchom stack"
        echo -e "  ./start-stack.sh check-ports   - Sprawdź i zwolnij porty"
        echo -e "  ./start-stack.sh nuke          - Zatrzymaj WSZYSTKIE kontenery Docker"
        echo -e "  ./start-stack.sh status        - Pokaż status"
        echo -e "  ./start-stack.sh clean         - Wyczyść stack"
        # ... inne opcje
        ;;
esac