# simulator/simulator.py
import paho.mqtt.client as mqtt
import json
import time
import random
import os

MQTT_HOST = os.getenv('MQTT_HOST', 'localhost')
MQTT_PORT = int(os.getenv('MQTT_PORT', 1883))
TOPIC = "sensors/temperature"

client = mqtt.Client()

def on_connect(client, userdata, flags, rc):
    print(f"Connected to MQTT broker with result code {rc}")

def main():
    client.on_connect = on_connect
    client.connect(MQTT_HOST, MQTT_PORT, 60)
    client.loop_start()
    
    print("Starting MQTT simulator...")
    
    try:
        while True:
            # Symuluj dane temperatury
            temperature = round(20 + random.uniform(-5, 5), 2)
            humidity = round(50 + random.uniform(-10, 10), 2)
            
            payload = {
                "temperature": temperature,
                "humidity": humidity,
                "timestamp": int(time.time()),
                "sensor_id": "sensor_001"
            }
            
            client.publish(TOPIC, json.dumps(payload))
            print(f"Published: {payload}")
            
            time.sleep(5)
            
    except KeyboardInterrupt:
        print("Stopping simulator...")
        client.loop_stop()
        client.disconnect()

if __name__ == "__main__":
    main()