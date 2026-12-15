"""Serviço para o plugin do DankMaterialShell: comandos JSON por stdin, respostas por stdout.

Uma mensagem por linha.

Comandos:
    {"cmd": "listar"}
    {"cmd": "estado", "id": "..."}
    {"cmd": "ligar",  "id": "...", "ligada": true, "canal": 1}   # canal: só interruptores (opcional)
    {"cmd": "cor",    "id": "...", "cor": "#rrggbb", "brilho": 1-100}
    {"cmd": "branco", "id": "...", "brilho": 1-100, "temperatura": 0-100}

Respostas:
    {"tipo": "lampadas", "lista": [{"id": "...", "nome": "..."}]}
    {"tipo": "estado", "id": "...", "estado": {...}}
    {"tipo": "erro", "id": "...", "mensagem": "..."}
"""

import json
import sys
import threading

from controladora.lampada import carregar_lampadas

_saida = threading.Lock()


def responder(mensagem):
    with _saida:
        sys.stdout.write(json.dumps(mensagem, ensure_ascii=False) + "\n")
        sys.stdout.flush()


class Fila:
    """Uma thread por lâmpada; só o comando mais recente espera na fila.

    Enquanto o usuário arrasta um slider, os valores intermediários são
    descartados. Um pedido de leitura não descarta um comando pendente.
    """

    def __init__(self, lampada):
        self.lampada = lampada
        self._pendente = None
        self._condicao = threading.Condition()
        threading.Thread(target=self._laco, daemon=True).start()

    def enviar(self, acao=None):
        with self._condicao:
            if acao is None and self._pendente is not None:
                pass  # o comando pendente já devolve o estado ao terminar
            else:
                self._pendente = acao or (lambda l: None)
            self._condicao.notify()

    def _laco(self):
        while True:
            with self._condicao:
                while self._pendente is None:
                    self._condicao.wait()
                acao, self._pendente = self._pendente, None
            try:
                acao(self.lampada)
                responder({"tipo": "estado", "id": self.lampada.id, "estado": self.lampada.estado()})
            except Exception as e:
                responder({"tipo": "erro", "id": self.lampada.id, "mensagem": str(e) or e.__class__.__name__})


def main():
    lampadas = carregar_lampadas()
    filas = {l.id: Fila(l) for l in lampadas}

    for linha in sys.stdin:
        try:
            pedido = json.loads(linha)
            cmd = pedido["cmd"]
            if cmd == "listar":
                responder({"tipo": "lampadas", "lista": [{"id": l.id, "nome": l.nome, "tipo": l.tipo} for l in lampadas]})
                continue
            fila = filas.get(pedido.get("id"))
            if fila is None:
                responder({"tipo": "erro", "id": pedido.get("id"), "mensagem": "Lâmpada desconhecida"})
            elif cmd == "estado":
                fila.enviar()
            elif cmd == "ligar":
                ligada = bool(pedido.get("ligada", True))
                canal = pedido.get("canal")
                if canal is None:
                    fila.enviar(lambda l, v=ligada: l.ligar(v))
                else:
                    # Uma fila por tecla: cliques em teclas diferentes não se descartam
                    canal = int(canal)
                    chave = (fila.lampada.id, canal)
                    if chave not in filas:
                        filas[chave] = Fila(fila.lampada)
                    filas[chave].enviar(lambda l, v=ligada, c=canal: l.ligar(v, c))
            elif cmd == "cor":
                cor, brilho = str(pedido["cor"]), int(pedido.get("brilho", 100))
                fila.enviar(lambda l, c=cor, b=brilho: l.definir_cor(c, b))
            elif cmd == "branco":
                brilho, temperatura = int(pedido.get("brilho", 100)), int(pedido.get("temperatura", 50))
                fila.enviar(lambda l, b=brilho, t=temperatura: l.definir_branco(b, t))
            else:
                responder({"tipo": "erro", "id": pedido.get("id"), "mensagem": f"Comando desconhecido: {cmd}"})
        except (ValueError, KeyError, TypeError) as e:
            responder({"tipo": "erro", "id": None, "mensagem": f"Pedido inválido: {e}"})


if __name__ == "__main__":
    main()
