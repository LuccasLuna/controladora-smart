"""Comunicação com lâmpadas Tuya / Smart Life pela rede Wi-Fi (protocolo local, sem nuvem)."""

import colorsys
import ipaddress
import json
import socket
import threading
import time
from pathlib import Path

import tinytuya

PASTA_CONFIG = Path(__file__).resolve().parent.parent
CATEGORIAS_LUZ = {"dj", "dd", "xdd", "fwd", "dc", "fsd", "tyndj"}


def _ip_local():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.connect(("192.0.2.1", 9))  # não envia nada; só escolhe a interface da rota padrão
        return s.getsockname()[0]


def ip_pelo_mac(mac):
    """Descobre o IP atual de um MAC na rede local (/24) usando a tabela ARP.

    Alternativa à busca UDP do tinytuya, que não funciona quando o firewall
    bloqueia os anúncios das lâmpadas.
    """
    mac = mac.lower()

    def procurar_arp():
        try:
            for linha in Path("/proc/net/arp").read_text().splitlines()[1:]:
                campos = linha.split()
                if len(campos) >= 4 and campos[3].lower() == mac:
                    return campos[0]
        except OSError:
            pass
        return None

    if (ip := procurar_arp()):
        return ip
    # Força o kernel a resolver o ARP de toda a sub-rede e consulta de novo
    rede = ipaddress.ip_network(f"{_ip_local()}/24", strict=False)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        for host in rede.hosts():
            try:
                s.sendto(b"", (str(host), 6668))
            except OSError:
                pass
    time.sleep(1.5)
    return procurar_arp()


class Lampada:
    tipo = "lampada"

    def __init__(self, nome, dev_id, chave, ip=None, versao=None, mac=None):
        self.nome = nome
        self.id = dev_id
        self.chave = chave
        self.ip = ip
        self.versao = versao
        self.mac = mac
        self._dispositivo = None
        self._falhou = False
        self._trava = threading.Lock()

    def _localizar(self):
        """Atualiza ip/versão quando desconhecidos ou após uma falha (o IP pode ter mudado)."""
        if self.mac and (self._falhou or not self.ip):
            self.ip = ip_pelo_mac(self.mac) or self.ip
        if not self.ip or not self.versao:
            encontrado = tinytuya.find_device(self.id)
            if encontrado and encontrado.get("ip"):
                self.ip = self.ip or encontrado["ip"]
                self.versao = self.versao or float(encontrado.get("version") or 3.3)
        if not self.ip:
            raise RuntimeError(
                f"'{self.nome}' não encontrada na rede. "
                "Verifique se ela está energizada e no mesmo Wi-Fi."
            )
        self.versao = self.versao or 3.5
        self._falhou = False

    _classe = tinytuya.BulbDevice

    def _conectar(self):
        if self._dispositivo is not None:
            return self._dispositivo
        self._localizar()
        self._dispositivo = self._classe(
            self.id, self.ip, self.chave, version=float(self.versao),
            connection_timeout=3, connection_retry_limit=2, connection_retry_delay=1,
        )
        return self._dispositivo

    def _executar(self, acao):
        with self._trava:
            try:
                resultado = acao(self._conectar())
            except Exception:
                # Força nova conexão (e nova busca de IP) na próxima tentativa
                self._dispositivo = None
                self._falhou = True
                raise
            if isinstance(resultado, dict) and "Error" in resultado:
                self._dispositivo = None
                self._falhou = True
                raise RuntimeError(resultado["Error"])
            return resultado

    def estado(self):
        """Retorna {ligada, modo ('cor'|'branco'), cor ('#rrggbb'|None), brilho, temperatura}."""
        def ler(d):
            s = d.state()
            if "Error" in s:
                return s
            modo = s.get("mode")
            info = {
                "ligada": bool(s.get("is_on")),
                "modo": "cor" if modo == "colour" else "branco",
                "temperatura": round(d.get_colourtemp_percentage(state=s)) if s.get("colourtemp") is not None else None,
            }
            if modo == "colour" and s.get("colour"):
                h, sat, v = d.colour_hsv(state=s)
                r, g, b = colorsys.hsv_to_rgb(h, sat, 1.0)
                info["cor"] = "#{:02x}{:02x}{:02x}".format(round(r * 255), round(g * 255), round(b * 255))
                info["brilho"] = round(v * 100)
            else:
                info["cor"] = None
                info["brilho"] = round(d.get_brightness_percentage(state=s))
            return info

        return self._executar(ler)

    def ligar(self, ligada):
        return self._executar(lambda d: d.turn_on() if ligada else d.turn_off())

    def definir_cor(self, cor_hex, brilho):
        r, g, b = (int(cor_hex[i:i + 2], 16) / 255 for i in (1, 3, 5))
        h, s, _ = colorsys.rgb_to_hsv(r, g, b)
        v = max(1, min(100, brilho)) / 100
        return self._executar(lambda d: d.set_hsv(h, s, v))

    def definir_branco(self, brilho, temperatura):
        brilho = max(1, min(100, brilho))
        temperatura = max(0, min(100, temperatura))
        return self._executar(lambda d: d.set_white_percentage(brilho, temperatura))


class Interruptor(Lampada):
    """Interruptor de parede Tuya com uma ou mais teclas (switch_1, switch_2, ...)."""

    tipo = "interruptor"
    _classe = tinytuya.OutletDevice

    def __init__(self, nome, dev_id, chave, ip=None, versao=None, mac=None, canais=None):
        super().__init__(nome, dev_id, chave, ip, versao, mac)
        self.canais = canais or [{"dp": 1, "nome": nome}]

    def estado(self):
        """Retorna {ligada (alguma tecla ligada), canais: [{dp, nome, ligada}]}."""
        def ler(d):
            s = d.status()
            if "Error" in s:
                return s
            dps = s.get("dps", {})
            canais = [{"dp": c["dp"], "nome": c["nome"], "ligada": bool(dps.get(str(c["dp"])))} for c in self.canais]
            return {"ligada": any(c["ligada"] for c in canais), "canais": canais}

        return self._executar(ler)

    def ligar(self, ligada, canal=None):
        """Liga/desliga uma tecla (dp) ou, sem canal, todas."""
        if canal is not None:
            return self._executar(lambda d: d.set_status(ligada, int(canal)))
        return self._executar(lambda d: d.set_multiple_values({str(c["dp"]): ligada for c in self.canais}))

    def definir_cor(self, cor_hex, brilho):
        raise RuntimeError(f"'{self.nome}' é um interruptor; não muda de cor")

    definir_branco = definir_cor


def eh_luz(dispositivo):
    """Filtra o devices.json do wizard: só lâmpadas/luminárias (não interruptores, tomadas...)."""
    codigos = {m.get("code") for m in (dispositivo.get("mapping") or {}).values()}
    if codigos:
        return bool(codigos & {"switch_led", "colour_data", "colour_data_v2", "bright_value", "bright_value_v2"})
    return dispositivo.get("category", "dj") in CATEGORIAS_LUZ


def _lampadas_do_wizard(pasta):
    """Luzes do devices.json/snapshot.json gerados pelo wizard do tinytuya."""
    devices = pasta / "devices.json"
    if not devices.exists():
        return []
    redes = {}
    snapshot = pasta / "snapshot.json"
    if snapshot.exists():
        for d in json.loads(snapshot.read_text(encoding="utf-8")).get("devices", []):
            redes[d["id"]] = (d.get("ip") or None, d.get("ver") or None)

    lampadas = []
    for d in json.loads(devices.read_text(encoding="utf-8")):
        if not d.get("key") or not eh_luz(d):
            continue
        ip, versao = redes.get(d["id"], (d.get("ip") or None, d.get("version") or None))
        lampadas.append(Lampada(d.get("name") or d["id"], d["id"], d["key"], ip, versao, d.get("mac")))
    return lampadas


def carregar_lampadas(pasta=PASTA_CONFIG):
    """Junta config.json (manual, tem prioridade) com as luzes do wizard do tinytuya.

    Uma luz que está só no devices.json (ex.: lâmpada nova depois de rodar o wizard
    de novo) aparece sem precisar editar o config.json.
    """
    dispositivos = []
    config = pasta / "config.json"
    if config.exists():
        for i in json.loads(config.read_text(encoding="utf-8")):
            args = (i.get("nome", i["id"]), i["id"], i["chave"], i.get("ip"), i.get("versao"), i.get("mac"))
            if i.get("tipo") == "interruptor":
                dispositivos.append(Interruptor(*args, canais=i.get("canais")))
            else:
                dispositivos.append(Lampada(*args))

    conhecidos = {d.id for d in dispositivos}
    dispositivos += [l for l in _lampadas_do_wizard(pasta) if l.id not in conhecidos]
    return dispositivos
