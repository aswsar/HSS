#!/bin/bash

# iot-stack/start-stack.sh
# KOMPLETNA WERSJA Z WSZYSTKIMI POPRAWKAMI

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

# FUNKCJA: Zatrzymanie systemowego mosquitto i innych usług
kill_system_services() {
    log "🛑 Zatrzymywanie systemowych usług konfliktujących..."
    
    # Snap mosquitto
    if snap list 2>/dev/null | grep -q mosquitto; then
        warn " Znaleziono mosquitto w snap - zatrzymywanie..."
        sudo snap stop mosquitto 2>/dev/null || true
        sudo snap remove mosquitto 2>/dev/null || true
    fi
    
    # Systemowe usługi
    local conflicting_services=("mosquitto" "influxdb" "grafana-server" "nodered")
    
    for service in "${conflicting_services[@]}"; do
        if systemctl is-active --quiet $service 2>/dev/null; then
            warn " Zatrzymywanie usługi systemowej: $service"
            sudo systemctl stop $service 2>/dev/null || true
            sudo systemctl disable $service 2>/dev/null || true
        fi
    done
    
    # Zabij wszystkie procesy mosquitto/MQTT
    if pgrep mosquitto >/dev/null; then
        warn " Znaleziono procesy mosquitto - zabijanie..."
        sudo pkill -9 mosquitto 2>/dev/null || true
    fi
}

# FUNKCJA: Nuka portów - ZAWSZE DZIAŁA
nuke_ports() {
    log "💥 URUCHAMIANIE NUKI PORTÓW..."
    
    local ports=("1883" "9001" "1880" "8086" "3000")
    
    for port in "${ports[@]}"; do
        echo -n "  Port $port... "
        
        # 6 METOD NA RAZ
        sudo fuser -k $port/tcp 2>/dev/null || true
        sudo fuser -k $port/udp 2>/dev/null || true
        sudo killall -9 $(sudo lsof -ti:$port 2>/dev/null) 2>/dev/null || true
        sudo pkill -f ":$port" 2>/dev/null || true
        
        # SS method
        for pid in $(sudo ss -tulpn 2>/dev/null | grep ":$port " | awk '{print $7}' | cut -d= -f2 | cut -d, -f1); do
            sudo kill -9 $pid 2>/dev/null || true
        done
        
        # Netstat method
        for pid in $(sudo netstat -tulpn 2>/dev/null | grep ":$port " | awk '{print $7}' | cut -d/ -f1); do
            sudo kill -9 $pid 2>/dev/null || true
        done
        
        echo "✅"
    done
    
    log "🎯 NUKA PORTÓW ZAKOŃCZONA"
}

# Funkcja sprawdzania portów
check_ports() {
    log "🔍 Sprawdzanie portów..."
    
    local ports=("1883" "9001" "1880" "8086" "3000")
    local busy_ports=()
    
    for port in "${ports[@]}"; do
        if sudo ss -tulpn 2>/dev/null | grep -q ":${port} "; then
            busy_ports+=("$port")
            warn "  Port $port ZAJĘTY"
            
            # Pokaż co używa portu
            echo "    Proces:"
            sudo lsof -i :$port 2>/dev/null | head -2 || sudo ss -tulpn | grep ":$port " | head -1
        else
            log "  Port $port wolny"
        fi
    done
    
    if [ ${#busy_ports[@]} -gt 0 ]; then
        error "Zajęte porty: ${busy_ports[*]}"
        read -p "💥 Uruchomić NUKĘ PORTÓW? (T/n): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Nn]$ ]]; then
            error "Porty zajęte - nie można uruchomić stacka"
            exit 1
        else
            nuke_ports
            check_ports_after_nuke
        fi
    else
        log "✅ Wszystkie porty wolne"
    fi
}

check_ports_after_nuke() {
    log "🔍 Sprawdzanie portów po nuce..."
    local ports=("1883" "9001" "1880" "8086" "3000")
    local still_busy=()
    
    for port in "${ports[@]}"; do
        if sudo ss -tulpn 2>/dev/null | grep -q ":${port} "; then
            still_busy+=("$port")
            error "  Port $port NADAL zajęty!"
        else
            log "  Port $port wolny"
        fi
    done
    
    if [ ${#still_busy[@]} -gt 0 ]; then
        error "🚨 KRYTYCZNY BŁĄD: Porty nadal zajęte: ${still_busy[*]}"
        error "🔧 Rozwiązania:"
        error "  1. Użyj: ./start-stack.sh nuke-all"
        error "  2. Zrestartuj komputer"
        error "  3. Użyj alternatywnych portów"
        exit 1
    fi
}

# Funkcja czyszczenia Docker
cleanup_docker() {
    log "🧹 Czyszczenie Docker..."
    
    # Zatrzymaj i usuń WSZYSTKIE kontenery z naszego stacka
    docker-compose down 2>/dev/null || true
    
    # Zatrzymaj i usuń kontenery po nazwach (na wypadek)
    local containers=("mqtt-broker" "node-red" "influxdb" "grafana" "mqtt-simulator")
    for container in "${containers[@]}"; do
        if docker ps -a | grep -q $container; then
            log " Usuwanie kontenera: $container"
            docker stop $container 2>/dev/null || true
            docker rm $container 2>/dev/null || true
        fi
    done
    
    # Usuń sieć
    docker network rm iotnet 2>/dev/null || true
    
    # Wyczyść nieużywane zasoby
    docker system prune -f 2>/dev/null || true
    
    # Dodatkowe czyszczenie - zatrzymaj wszystkie kontenery używające naszych portów
    for port in 1883 9001 1880 8086 3000; do
        local container=$(docker ps --format "table {{.Names}}\t{{.Ports}}" | grep ":$port->" | awk '{print $1}')
        if [ -n "$container" ]; then
            log " Usuwanie kontenera używającego portu $port: $container"
            docker stop $container 2>/dev/null || true
            docker rm $container 2>/dev/null || true
        fi
    done
}

# Funkcja zarządzania siecią
setup_network() {
    log "🔗 Konfiguracja sieci Docker..."
    
    # Jeśli sieć istnieje, użyj jej
    if docker network ls | grep -q iotnet; then
        log " Sieć iotnet już istnieje - używam istniejącej"
    else
        log " Tworzenie nowej sieci iotnet..."
        docker network create iotnet
    fi
}

# Funkcja sprawdzająca YAML
check_yaml() {
    log "📄 Sprawdzanie poprawności docker-compose.yml..."
    if ! docker-compose config -q; then
        error "Błąd w pliku docker-compose.yml!"
        exit 1
    fi
    log "✓ Plik YAML poprawny"
}

# Funkcja tworząca strukturę
create_structure() {
    log "📁 Tworzenie struktury katalogów..."
    
    mkdir -p stack/mosquitto/{config,data,log}
    mkdir -p stack/nodered/data
    mkdir -p stack/influxdb/{data,config}
    mkdir -p stack/grafana/data
    mkdir -p simulator
}

# Funkcja tworząca pliki konfiguracyjne
create_configs() {
    # Mosquitto config - NAPRAWIONE
    if [ ! -f "stack/mosquitto/config/mosquitto.conf" ]; then
        log "📝 Tworzenie konfiguracji Mosquitto..."
        # Upewnij się że katalog istnieje
        mkdir -p stack/mosquitto/config
        cat > stack/mosquitto/config/mosquitto.conf << 'EOF'
listener 1883
allow_anonymous true

listener 9001
protocol websockets
allow_anonymous true

persistence true
persistence_location /mosquitto/data/
log_dest file /mosquitto/log/mosquitto.log
EOF
    fi

    # Reszta bez zmian...
    # Requirements dla simulatora
    if [ ! -f "simulator/requirements.txt" ]; then
        log "📝 Tworzenie requirements.txt..."
        echo "paho-mqtt" > simulator/requirements.txt
    fi

    # Simulator Python
    if [ ! -f "simulator/simulator.py" ]; then
        log "📝 Tworzenie simulator.py..."
        cat > simulator/simulator.py << 'EOF'
import paho.mqtt.client as mqtt
import json
import time
import random
import os

MQTT_HOST = os.getenv('MQTT_HOST', 'broker')
MQTT_PORT = int(os.getenv('MQTT_PORT', 1883))
TOPIC = "sensors/temperature"

def on_connect(client, userdata, flags, rc):
    if rc == 0:
        print(f"Connected to MQTT broker at {MQTT_HOST}:{MQTT_PORT}")
    else:
        print(f"Failed to connect, return code {rc}")

def main():
    client = mqtt.Client()
    client.on_connect = on_connect
    
    try:
        client.connect(MQTT_HOST, MQTT_PORT, 60)
        client.loop_start()
        
        print("Starting MQTT simulator...")
        
        while True:
            temperature = round(20 + random.uniform(-5, 5), 2)
            humidity = round(50 + random.uniform(-10, 10), 2)
            
            payload = {
                "temperature": temperature,
                "humidity": humidity,
                "timestamp": int(time.time() * 1000),
                "sensor_id": "sensor_001"
            }
            
            client.publish(TOPIC, json.dumps(payload))
            print(f"Published: {payload}")
            time.sleep(5)
            
    except Exception as e:
        print(f"Error: {e}")
    finally:
        client.loop_stop()
        client.disconnect()

if __name__ == "__main__":
    main()
EOF
    fi
}

# Funkcja sprawdzająca status
check_status() {
    log "📊 Sprawdzanie statusu kontenerów..."
    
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
    
    # Sprawdź które serwisy działają
    local running_count=$(echo "$running_containers" | wc -w)
    local total_count=$(echo "$all_containers" | wc -w)
    
    echo -e "\n${YELLOW}=== PODSUMOWANIE ===${NC}"
    log "Uruchomione: $running_count/$total_count serwisów"
    
    # Sprawdź status każdego serwisu
    for service in broker influxdb nodered grafana simulator; do
        if echo "$running_containers" | grep -q "$service"; then
            log "✓ $service: DZIAŁA"
        else
            local status=$(docker-compose ps $service 2>/dev/null | tail -1 | awk '{print $4}')
            if [ "$status" == "Up" ] || [ "$status" == "running" ]; then
                log "✓ $service: DZIAŁA"
            else
                error "✗ $service: NIE DZIAŁA ($status)"
            fi
        fi
    done
    
    # Pokaż dostępne serwisy tylko jeśli coś działa
    if [ $running_count -gt 0 ]; then
        echo -e "\n${YELLOW}=== DOSTĘPNE SERWISY ===${NC}"
        
        if echo "$running_containers" | grep -q "nodered"; then
            log "Node-RED:  http://localhost:1880"
        else
            warn "Node-RED:  NIE DOSTĘPNE"
        fi
        
        if echo "$running_containers" | grep -q "grafana"; then
            log "Grafana:   http://localhost:3000 (admin/admin123)"
        else
            warn "Grafana:   NIE DOSTĘPNE"
        fi
        
        if echo "$running_containers" | grep -q "influxdb"; then
            log "InfluxDB:  http://localhost:8086 (admin/admin123)"
        else
            warn "InfluxDB:  NIE DOSTĘPNE"
        fi
        
        if echo "$running_containers" | grep -q "broker"; then
            log "MQTT:      localhost:1883"
            log "MQTT WS:   localhost:9001"
        else
            warn "MQTT:      NIE DOSTĘPNE"
        fi
    else
        echo -e "\n${RED}=== BRAK DZIAŁAJĄCYCH SERWISÓW ===${NC}"
        warn "Żaden serwis nie jest uruchomiony"
        echo -e "\nUżyj: ./start-stack.sh up"
    fi
}

# Główna logika
case "${1:-up}" in
    "up"|"start")
        log "🚀 Uruchamianie IoT Stack..."
        kill_system_services
        check_ports
        check_yaml
        cleanup_docker
        setup_network
        create_structure
        create_configs
        
        log "🐳 Uruchamianie kontenerów..."
        if docker-compose up -d; then
            log "⏳ Oczekiwanie na inicjalizację (30s)..."
            sleep 30
            check_status
            echo -e "\n${GREEN}🎉 Stack uruchomiony pomyślnie!${NC}"
        else
            error "💥 Błąd podczas uruchamiania kontenerów!"
            exit 1
        fi
        ;;
        
    "down"|"stop")
        log "🛑 Zatrzymywanie IoT Stack..."
        docker-compose down
        ;;
        
    "restart")
        log "🔄 Restartowanie IoT Stack..."
        docker-compose restart
        sleep 10
        check_status
        ;;
        
    "status")
        check_status
        ;;
        
    "logs")
        docker-compose logs -f ${2:-}
        ;;
        
    "clean")
        log "🧹 Czyszczenie stacku..."
        cleanup_docker
        ;;
        
    "check-ports")
        check_ports
        ;;
        
    "nuke-ports")
        nuke_ports
        ;;
        
    "nuke-all")
        log "💣💣💣 CAŁKOWITA NUKA SYSTEMU 💣💣💣"
        kill_system_services
        nuke_ports
        cleanup_docker
        sudo docker system prune -af --volumes 2>/dev/null || true
        log "✅ SYSTEM WYCZYSZCZONY DO ZERA"
        ;;
        
    *)
        echo -e "${YELLOW}Użycie:${NC}"
        echo -e "  ./start-stack.sh up           - Uruchom stack"
        echo -e "  ./start-stack.sh down         - Zatrzymaj stack"
        echo -e "  ./start-stack.sh restart      - Restartuj stack"
        echo -e "  ./start-stack.sh status       - Pokaż status"
        echo -e "  ./start-stack.sh logs [service] - Pokaż logi"
        echo -e "  ./start-stack.sh clean        - Wyczyść stack"
        echo -e "  ./start-stack.sh check-ports  - Sprawdź porty"
        echo -e "  ./start-stack.sh nuke-ports   - Zwalnia porty na 100%"
        echo -e "  ./start-stack.sh nuke-all     - CAŁKOWITE czyszczenie"
        ;;
esac