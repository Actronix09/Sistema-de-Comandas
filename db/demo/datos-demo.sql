-- =====================================================================
--  datos-demo.sql — La capa de la demo pública sobre los datos de la Práctica 4
--
--  Corre después de 03-poblar.sh, que carga los datos de la Práctica 4 (240
--  eventos, 200 usuarios, el menú del salón y 37 mil comandas), y antes de
--  03-contrasenas-desarrollo.sql, que les pone Demo_123. a todos los usuarios.
--  En lilyth se monta como 03b-datos-demo.sql; la demo se reinicia cada noche.
--
--  Deja una base chica que se pueda recorrer en la demo:
--    1. Las cuentas de los botones del login (meseroDemo1, meseroDemo2,
--       cocinaDemo1 en la cocina, cocinaDemo2 en el bar, cajeroDemo y adminDemo).
--    2. Solo 12 eventos: el que está en curso, los 6 finalizados más recientes
--       y los 5 programados más próximos.
--    3. El personal es solo el de la demo: todas las mesas, comandas y pagos
--       pasan a esas cuentas y los 200 usuarios de la práctica se borran.
--    4. Cada evento queda chico: 4 mesas (2 por mesero), hasta 2 cuentas por
--       mesa y hasta 4 comandas por cuenta. El menú se reduce a los productos
--       de 4 paquetes (unos 40) y los pagos se rehacen para que las cuentas
--       cerradas sigan saldadas. Quedan unas 180 comandas, unas 20 de hoy.
--    5. Todas las fechas se recorren los mismos días para que el evento en
--       curso sea hoy: los finalizados siguen en el pasado y los programados
--       en el futuro. Sus comandas quedan en horas recientes.
--    6. Los dos paquetes que más se piden en ese evento, como incluidos: el
--       mesero ve "Incluido · quedan N" y esas comandas cuestan 0. Necesita la
--       migración 003 (modo_cobro de acuerdo).
--  Corre como superusuario mientras se crea la base, así que puede apagar un
--  momento el disparador que impide cambiar el precio de una comanda (pasos 4 y 6).
--  Todo se busca por estado o por nombre, sin números fijos de los datos.
-- =====================================================================

BEGIN;

-- 1. Usuarios de los botones del login, después de los 200 de la Práctica 4
INSERT INTO usuario (id_usuario, nombre, usuario, fecha_nacimiento, contrasena_hash, rol) VALUES
    (201, 'Mesero Demo 1', 'meseroDemo1', DATE '1998-04-12', 'se-reemplaza-en-04', 'mesero'),
    (202, 'Mesero Demo 2', 'meseroDemo2', DATE '2001-09-30', 'se-reemplaza-en-04', 'mesero'),
    (203, 'Cocina Demo 1', 'cocinaDemo1', DATE '1990-01-05', 'se-reemplaza-en-04', 'bar_cocina'),
    (204, 'Cocina Demo 2', 'cocinaDemo2', DATE '1995-07-21', 'se-reemplaza-en-04', 'bar_cocina'),
    (205, 'Cajero Demo',   'cajeroDemo',  DATE '1985-11-02', 'se-reemplaza-en-04', 'cajero_admin'),
    (206, 'Admin Demo',    'adminDemo',   DATE '1982-03-15', 'se-reemplaza-en-04', 'cajero_admin');
INSERT INTO mesero (id_usuario, turno_asignado) VALUES (201, 'vespertino'), (202, 'nocturno');
-- cocinaDemo2 está en la estación de bar: alguien tiene que preparar las bebidas
INSERT INTO bar_cocina (id_usuario, estacion_asignada) VALUES (203, 'cocina'), (204, 'bar');
INSERT INTO cajero_admin (id_usuario, nivel_acceso, caja_asignada) VALUES (205, 'cajero', 1), (206, 'administrador', 2);

-- 2. Los 12 eventos que se quedan
CREATE TEMP TABLE en_curso ON COMMIT DROP AS
SELECT numero_evento, numero_asistentes, fecha FROM evento WHERE estado = 'en_curso';

CREATE TEMP TABLE se_quedan ON COMMIT DROP AS
SELECT numero_evento FROM en_curso
UNION ALL
(SELECT numero_evento FROM evento WHERE estado = 'finalizado'
  ORDER BY fecha DESC, numero_evento DESC LIMIT 6)
UNION ALL
(SELECT numero_evento FROM evento WHERE estado = 'programado'
  ORDER BY fecha, numero_evento LIMIT 5);

-- Lo de los demás eventos se borra de las hojas hacia arriba: pagos y comandas
-- apuntan a la cuenta con RESTRICT, igual que el anticipo y la cuenta del
-- anfitrión. Mesas, cuentas, organizadores y acuerdos se van en cascada.
DELETE FROM pago     WHERE numero_evento NOT IN (SELECT numero_evento FROM se_quedan);
DELETE FROM comanda  WHERE numero_evento NOT IN (SELECT numero_evento FROM se_quedan);
DELETE FROM anticipo WHERE numero_evento NOT IN (SELECT numero_evento FROM se_quedan);
UPDATE evento SET secuencial_anfitrion = NULL WHERE numero_evento NOT IN (SELECT numero_evento FROM se_quedan);
DELETE FROM evento   WHERE numero_evento NOT IN (SELECT numero_evento FROM se_quedan);

-- 3. El personal de la demo. Las mesas impares las atiende Mesero Demo 1 y las
-- pares Mesero Demo 2; cada comanda y cada propina son del mesero de su mesa.
UPDATE mesa SET id_mesero = CASE WHEN numero_mesa % 2 = 1 THEN 201 ELSE 202 END;

UPDATE comanda co SET id_mesero = m.id_mesero
  FROM cuenta c JOIN mesa m ON m.numero_evento = c.numero_evento AND m.numero_mesa = c.numero_mesa
 WHERE co.numero_evento = c.numero_evento AND co.secuencial = c.secuencial;

-- Las bebidas las prepara el bar y lo demás la cocina, como pide tg_comanda_estacion
UPDATE comanda co SET id_bar_cocina = CASE WHEN p.categoria = 'bebidas' THEN 204 ELSE 203 END
  FROM producto p
 WHERE p.id_producto = co.id_producto AND co.id_bar_cocina IS NOT NULL;

UPDATE comanda SET id_cajero_cancela = 205 WHERE id_cajero_cancela IS NOT NULL;

UPDATE pago pa SET id_cajero = 205,
                   id_mesero_propina = CASE WHEN pa.id_mesero_propina IS NULL THEN NULL ELSE m.id_mesero END
  FROM cuenta c JOIN mesa m ON m.numero_evento = c.numero_evento AND m.numero_mesa = c.numero_mesa
 WHERE pa.numero_evento = c.numero_evento AND pa.secuencial = c.secuencial;

-- Los 200 usuarios de la práctica ya no tienen nada a su nombre
DELETE FROM usuario WHERE id_usuario NOT BETWEEN 201 AND 206;
SELECT setval(pg_get_serial_sequence('usuario', 'id_usuario'), (SELECT max(id_usuario) FROM usuario));

-- 4. Una demo chica. En cada evento se quedan 4 mesas (2 por mesero), hasta
-- 2 cuentas por mesa y hasta 4 comandas por cuenta, y el menú se reduce a los
-- productos de 4 paquetes. Los pagos se rehacen al final para que cada cuenta
-- cerrada quede saldada con las comandas que le quedan.

-- De cada cuenta pagada se guarda cómo se pagó, para rehacer su pago al final
CREATE TEMP TABLE como_se_pago ON COMMIT DROP AS
SELECT DISTINCT ON (numero_evento, secuencial)
       numero_evento, secuencial, forma_pago,
       max(fecha_hora) OVER (PARTITION BY numero_evento, secuencial) AS fecha_hora,
       bool_or(monto_propina IS NOT NULL) OVER (PARTITION BY numero_evento, secuencial) AS con_propina
  FROM pago
 ORDER BY numero_evento, secuencial, numero_pago;
DELETE FROM pago;

CREATE TEMP TABLE cuentas_que_quedan ON COMMIT DROP AS
SELECT numero_evento, secuencial
  FROM (SELECT numero_evento, secuencial,
               row_number() OVER (PARTITION BY numero_evento, numero_mesa ORDER BY secuencial) AS n
          FROM cuenta WHERE numero_mesa <= 4) c
 WHERE n <= 2;

-- De cada cuenta se quedan hasta 4 comandas, primero una de cada estado, para
-- que cocina y caja sigan viendo pendientes, en preparación, listas y entregadas
CREATE TEMP TABLE comandas_que_quedan ON COMMIT DROP AS
SELECT id_comanda
  FROM (SELECT id_comanda,
               row_number() OVER (PARTITION BY numero_evento, secuencial
                                  ORDER BY n_estado, fecha_hora, id_comanda) AS n
          FROM (SELECT co.*,
                       row_number() OVER (PARTITION BY numero_evento, secuencial, estado
                                          ORDER BY fecha_hora, id_comanda) AS n_estado
                  FROM comanda co
                 WHERE (numero_evento, secuencial) IN (SELECT numero_evento, secuencial FROM cuentas_que_quedan)) x) y
 WHERE n <= 4;

UPDATE evento SET secuencial_anfitrion = NULL
 WHERE (numero_evento, secuencial_anfitrion) NOT IN (SELECT numero_evento, secuencial FROM cuentas_que_quedan);
DELETE FROM comanda WHERE id_comanda NOT IN (SELECT id_comanda FROM comandas_que_quedan);
DELETE FROM cuenta  WHERE (numero_evento, secuencial) NOT IN (SELECT numero_evento, secuencial FROM cuentas_que_quedan);
DELETE FROM mesa    WHERE numero_mesa > 4;

-- Con 4 mesas, unos 30 a 40 invitados; lo acordado en un paquete no pasa de ahí
UPDATE evento SET numero_asistentes = 30 + numero_asistentes % 11;
UPDATE acuerdo a SET cantidad_acordada = e.numero_asistentes
  FROM evento e
 WHERE e.numero_evento = a.numero_evento AND a.cantidad_acordada > e.numero_asistentes;

-- El menú: los productos de los 4 paquetes que más eventos acordaron, el más
-- pedido de cada categoría (para que ninguna se quede vacía) y los productos
-- principales de las variantes que entraron
CREATE TEMP TABLE paquetes_que_quedan ON COMMIT DROP AS
SELECT p.numero_paquete
  FROM paquete p LEFT JOIN acuerdo a USING (numero_paquete)
 GROUP BY p.numero_paquete
 ORDER BY count(DISTINCT a.numero_evento) DESC, p.numero_paquete
 LIMIT 4;

CREATE TEMP TABLE menu ON COMMIT DROP AS
SELECT id_producto FROM paquete_producto
 WHERE numero_paquete IN (SELECT numero_paquete FROM paquetes_que_quedan)
UNION
(SELECT DISTINCT ON (p.categoria) p.id_producto
   FROM producto p JOIN comanda co USING (id_producto)
  GROUP BY p.categoria, p.id_producto
  ORDER BY p.categoria, count(*) DESC, p.id_producto);

INSERT INTO menu
SELECT DISTINCT p.id_producto_principal FROM producto p
 WHERE p.id_producto IN (SELECT id_producto FROM menu)
   AND p.id_producto_principal IS NOT NULL
   AND p.id_producto_principal NOT IN (SELECT id_producto FROM menu);

-- Las comandas de productos que salen del menú pasan a uno de la misma
-- categoría, así la estación que la prepara no cambia. Cobran el precio del
-- producto nuevo, salvo las incluidas en un paquete, que siguen en 0.
CREATE TEMP TABLE menu_numerado ON COMMIT DROP AS
SELECT id_producto, categoria, precio,
       row_number() OVER (PARTITION BY categoria ORDER BY id_producto) - 1 AS i,
       count(*) OVER (PARTITION BY categoria) AS de
  FROM producto WHERE id_producto IN (SELECT id_producto FROM menu);

ALTER TABLE comanda DISABLE TRIGGER tg_comanda_precio;
UPDATE comanda co
   SET id_producto = m.id_producto,
       precio_cobrado = CASE WHEN co.tipo_cobro = 'paquete' THEN 0 ELSE m.precio END
  FROM producto p, menu_numerado m
 WHERE p.id_producto = co.id_producto
   AND co.id_producto NOT IN (SELECT id_producto FROM menu)
   AND m.categoria = p.categoria AND m.i = co.id_comanda % m.de;
ALTER TABLE comanda ENABLE TRIGGER tg_comanda_precio;

-- Lo que queda fuera del menú se borra; las recetas se van en cascada. Las
-- variantes van primero porque apuntan a su producto principal.
DELETE FROM acuerdo WHERE numero_paquete NOT IN (SELECT numero_paquete FROM paquetes_que_quedan)
                       OR id_producto NOT IN (SELECT id_producto FROM menu);
DELETE FROM paquete WHERE numero_paquete NOT IN (SELECT numero_paquete FROM paquetes_que_quedan);
DELETE FROM paquete_producto WHERE id_producto NOT IN (SELECT id_producto FROM menu);
DELETE FROM producto WHERE id_producto NOT IN (SELECT id_producto FROM menu) AND id_producto_principal IS NOT NULL;
DELETE FROM producto WHERE id_producto NOT IN (SELECT id_producto FROM menu);
DELETE FROM ingrediente i WHERE NOT EXISTS (SELECT 1 FROM receta r WHERE r.id_ingrediente = i.id_ingrediente);

-- Cada cuenta cerrada con consumo recibe un solo pago por su total, con la
-- forma de pago y la hora del pago original y, si dejó propina, el 10 %
INSERT INTO pago (monto, forma_pago, fecha_hora, numero_evento, secuencial, id_cajero, id_mesero_propina, monto_propina)
SELECT v.total_acumulado + CASE WHEN s.con_propina THEN round(v.total_acumulado * 0.10) ELSE 0 END,
       s.forma_pago, s.fecha_hora, v.numero_evento, v.secuencial, 205,
       CASE WHEN s.con_propina THEN m.id_mesero END,
       CASE WHEN s.con_propina THEN round(v.total_acumulado * 0.10) END
  FROM v_cuenta v
  JOIN como_se_pago s ON s.numero_evento = v.numero_evento AND s.secuencial = v.secuencial
  JOIN mesa m ON m.numero_evento = v.numero_evento AND m.numero_mesa = v.numero_mesa
 WHERE v.estado = 'cerrada' AND v.total_acumulado > 0;

-- 5. Las fechas se recorren los mismos días para que el evento en curso sea hoy.
-- Las columnas de día, mes, año y hora son generadas y se recalculan solas.
CREATE TEMP TABLE corrimiento ON COMMIT DROP AS
SELECT CURRENT_DATE - fecha AS dias FROM en_curso;

UPDATE evento   SET fecha = fecha + (SELECT dias FROM corrimiento);
UPDATE anticipo SET fecha = fecha + (SELECT dias FROM corrimiento);
UPDATE comanda  SET fecha_hora = fecha_hora + (SELECT dias FROM corrimiento) * interval '1 day';
UPDATE pago     SET fecha_hora = fecha_hora + (SELECT dias FROM corrimiento) * interval '1 day';

-- Las comandas del evento en curso conservan su orden y sus rondas (las de una
-- misma ronda siguen teniendo la misma hora), pero se acercan al momento en que
-- se crea la base para que cocina las vea recientes.
UPDATE comanda co
   SET fecha_hora = now() - interval '2 minutes' - (x.ultima - co.fecha_hora) * 0.3
  FROM (SELECT max(fecha_hora) AS ultima FROM comanda
         WHERE numero_evento IN (SELECT numero_evento FROM en_curso)) AS x
 WHERE co.numero_evento IN (SELECT numero_evento FROM en_curso);

-- 6. Los dos paquetes cuyos productos más se piden en el evento, con una porción
-- por asistente y "al acabarse se cobra"
INSERT INTO acuerdo (numero_evento, numero_paquete, id_producto, cantidad_acordada, modo_cobro)
SELECT e.numero_evento, pp.numero_paquete, pp.id_producto, e.numero_asistentes, 'cobrar'
  FROM en_curso e
  JOIN paquete_producto pp ON pp.numero_paquete IN (
           SELECT pp2.numero_paquete
             FROM paquete_producto pp2
             JOIN comanda co ON co.id_producto = pp2.id_producto
            WHERE co.numero_evento = e.numero_evento AND co.estado <> 'cancelada'
            GROUP BY pp2.numero_paquete
            ORDER BY count(*) DESC, pp2.numero_paquete
            LIMIT 2)
ON CONFLICT DO NOTHING;

-- Las comandas que ya se habían levantado de esos productos se recalculan como
-- incluidas: el precio de una comanda no cambia (tg_comanda_precio), así que
-- el disparador se apaga solo mientras se crea la base. El evento en curso no
-- tiene pagos, así que ningún saldo se descuadra.
ALTER TABLE comanda DISABLE TRIGGER tg_comanda_precio;
UPDATE comanda SET precio_cobrado = 0, tipo_cobro = 'paquete'
 WHERE numero_evento IN (SELECT numero_evento FROM en_curso)
   AND estado <> 'cancelada' AND tipo_cobro = 'normal'
   AND id_producto IN (SELECT a.id_producto FROM acuerdo a
                        WHERE a.numero_evento IN (SELECT numero_evento FROM en_curso) AND a.modo_cobro <> 'aparte');
ALTER TABLE comanda ENABLE TRIGGER tg_comanda_precio;

COMMIT;
