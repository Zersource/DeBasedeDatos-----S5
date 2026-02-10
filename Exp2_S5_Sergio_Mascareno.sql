
================================================================================

  ACTIVIDAD SUMATIVA S5 
  Desarrollando un bloque PL/SQL 

  
  DESCRIPCION:
  Este script procesa todos los avances y súper avances de un año específico,
  y calcula cuánto hay que aportar a la SBIF según los tramos que tiene  
  definida la base de datos.
  
  Tablas que se generan:
  - DETALLE_APORTE_SBIF: guarda un registro por cada transacción
  - RESUMEN_APORTE_SBIF: guarda los totales por cad mes y tipo de transacción
  
  REGLAS DEL NEGOCIO:

  - El aporte se calcula sobre el monto total (lo que se avanzó más el interés)
  - Los porcentajes dependen del monto según esta tabla:
    * Entre $30.000 y $100.000: se cobra 1%
    * Entre $100.001 y $200.000: se cobra 2%
    * Entre $200.001 y $400.000: se cobra 3%
    * Entre $400.001 y $600.000: se cobra 4%
    * Entre $600.001 y $10.000.000: se cobra 7%
  - Solo se procesan los Avances (código 102) y Súper Avances (código 103)
  - Se va calculando el resumen mientras proceso el detalle ; no se necesita un cursor 
    separado para calcularlo al final

========================================================================================
*/


-- PASO 1: Se habilita la salida por pantalla

-- ============================================================================

SET SERVEROUTPUT ON SIZE 1000000;

-- ============================================================================

-- PASO 2: Declaro la variable BIND

-- ============================================================================

-- Variable BIND para el periodo a procesar
-- El usuario DEBE ingresar manualmente el año a procesar
-- Esto permite ejecutar el script para cualquier periodo
VARIABLE p_periodo NUMBER

-- Asignar el periodo actual
-- Para procesar otro año: EXEC :p_periodo := 2021;
EXEC :p_periodo := TO_NUMBER(TO_CHAR(SYSDATE, 'YYYY'));

-- ============================================================================

-- PASO 3: Bloque PL/SQL principal

-- ============================================================================

DECLARE

   -- -------------------------------------------------------------------------

   -- 3.1 TIPOS DE DATOS

   -- -------------------------------------------------------------------------
   
   -- VARRAY para los tipos de transacción que voy a procesar
   -- Se guardan  acá los códigos de Avances y Súper Avances
   -- 102 = Avance en Efectivo (interés 5%)
   -- 103 = Súper Avance en Efectivo (interés 10%)
   TYPE varray_tipos_trans IS VARRAY(2) OF NUMBER(4);
   v_tipos_trans varray_tipos_trans := varray_tipos_trans(102, 103);
   
   -- REGISTRO PL/SQL donde guardo toda la info de cada transacción
   -- Aca se mantienen organizados todos los datos mientras se procesan
   -- Permite tener todos los valores calculados en una sola estructura
   TYPE r_detalle_transaccion IS RECORD (
      numrun              NUMBER(10),
      dvrun               VARCHAR2(1),
      nro_tarjeta         NUMBER(30),
      nro_transaccion     NUMBER(10),
      fecha_transaccion   DATE,
      tipo_transaccion    VARCHAR2(40),
      monto_transaccion   NUMBER(10),
      tasa_interes        NUMBER(4,2),
      monto_con_interes   NUMBER(10),
      aporte_sbif         NUMBER(10)
   );
   
   reg_detalle r_detalle_transaccion;
   
   -- -------------------------------------------------------------------------

   -- 3.2 VARIABLES DE TRABAJO

   -- -------------------------------------------------------------------------
   
   -- Variables que hacen los cálculos de cada transacción
   v_monto_con_interes NUMBER(10);      -- El monto total con interés incluido
   v_porc_aporte       NUMBER(2);       -- Porcentaje según el tramo
   v_aporte_sbif       NUMBER(10);      -- Aporte calculado
   
   -- Variables donde se van acumulando los totales para el resumen
   -- Acá voy sumando en lugar de usar SUM en SQL
   v_monto_total_mes   NUMBER(10);      -- Acumulador de montos del mes
   v_aporte_total_mes  NUMBER(10);      -- Acumulador de aportes del mes
   
   -- Variables que generan contadores para la validación del proceso
   v_total_registros   NUMBER(10) := 0; -- Total esperado
   v_contador_proc     NUMBER(10) := 0; -- Procesados
   v_contador_det      NUMBER(10) := 0; -- Detalles insertados
   v_contador_res      NUMBER(10) := 0; -- Resúmenes insertados
   
   -- Variables auxiliares para construcción de datos
   v_mes_anno          VARCHAR2(6);     -- MMyyyy (ej: 012026)
   v_tasa_interes      NUMBER(4,2);     -- Tasa de interés
   
   -- -------------------------------------------------------------------------
   -- 3.3 EXCEPCIONES
   -- -------------------------------------------------------------------------
   
   -- Se ejecuta cuando no hay transaccines para el año que pedí
   -- Me permite terminar el proceso de forma ordenada sin que salga error
   exc_sin_transacciones EXCEPTION;
   
   -- EXCEPCION NO PREDEFINIDA DE ORACLE
   -- ORA-02291: Cuando se intenta insertar algo con una FK que no existe
   -- Por ejemplo si uso un código de tipo de transacción que no está en la tabla
   -- se captura este error específico para controlarlo
   exc_fk_violation EXCEPTION;
   PRAGMA EXCEPTION_INIT(exc_fk_violation, -2291);
   
   -- -------------------------------------------------------------------------

   -- 3.4 CURSOR PRINCIPAL (sin parámetros)

   -- -------------------------------------------------------------------------

   -- Se identifican los grupos únicos que se van a procesar (mes/año/tipo)
   -- NO se ocupa" GROUP BY " porque los cálculos se hacen en PL/SQL
   -- Proceso cada grupo completo antes de pasar al siguiente
   CURSOR cur_grupos IS
      SELECT DISTINCT 
             EXTRACT(MONTH FROM t.fecha_transaccion) AS mes,
             EXTRACT(YEAR FROM t.fecha_transaccion) AS anno,
             t.cod_tptran_tarjeta,
             tt.nombre_tptran_tarjeta AS tipo_transaccion,
             tt.tasaint_tptran_tarjeta AS tasa_interes
      FROM TRANSACCION_TARJETA_CLIENTE t
      INNER JOIN TIPO_TRANSACCION_TARJETA tt 
         ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
      WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :p_periodo
        AND t.cod_tptran_tarjeta IN (v_tipos_trans(1), v_tipos_trans(2))
      ORDER BY EXTRACT(MONTH FROM t.fecha_transaccion),
               EXTRACT(YEAR FROM t.fecha_transaccion),
               tt.nombre_tptran_tarjeta;
   
   -- -------------------------------------------------------------------------

   -- 3.5 CURSOR ANIDADO (con parametros)

   -- -------------------------------------------------------------------------

   -- Se obtienen todas las transacciones de un grupo específico
   -- Se usan como parámetros el mes, año y tipo  de transacción
   -- Así se desarrolla un proceso, que sería,  grupo por grupo de manera ordenada
   CURSOR cur_detalle(p_mes NUMBER, p_anno NUMBER, p_cod_tipo NUMBER) IS
      SELECT c.numrun,
             c.dvrun,
             t.nro_tarjeta,
             t.nro_transaccion,
             t.fecha_transaccion,
             t.monto_total_transaccion AS monto_transaccion
      FROM TRANSACCION_TARJETA_CLIENTE t
      INNER JOIN TARJETA_CLIENTE tc ON t.nro_tarjeta = tc.nro_tarjeta
      INNER JOIN CLIENTE c ON tc.numrun = c.numrun
      WHERE EXTRACT(MONTH FROM t.fecha_transaccion) = p_mes
        AND EXTRACT(YEAR FROM t.fecha_transaccion) = p_anno
        AND t.cod_tptran_tarjeta = p_cod_tipo
      ORDER BY t.fecha_transaccion, c.numrun;

-- ============================================================================

-- SECCION 4: AQUI SE DESARROLLA EL CÓDIGO PRINCIPAL

-- ============================================================================

BEGIN
   -- -------------------------------------------------------------------------

   -- 4.1 INICIO DEL SCRIPT
   -- -------------------------------------------------------------------------
   DBMS_OUTPUT.PUT_LINE('==========================================');
   DBMS_OUTPUT.PUT_LINE('CALCULO DE APORTES SBIF');
   DBMS_OUTPUT.PUT_LINE('==========================================');
   DBMS_OUTPUT.PUT_LINE('Periodo: ' || :p_periodo);
   DBMS_OUTPUT.PUT_LINE('');
   
   -- -------------------------------------------------------------------------
   -- 4.2 LIMPIAR LAS TABLAS ANTES DE EMPEZAR
   -- -------------------------------------------------------------------------
   -- TRUNCATE borra todo lo que haya en las tablas de resultado
   -- Por consiguiente, esto nos lleva a ejecutar el script varias veces sin que se duplique nada
   -- Es más rápido que DELETE 
   DBMS_OUTPUT.PUT_LINE('Limpiando tablas de resultado...');
   
   EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
   DBMS_OUTPUT.PUT_LINE('- Tabla DETALLE_APORTE_SBIF limpiada');
   
   EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';
   DBMS_OUTPUT.PUT_LINE('- Tabla RESUMEN_APORTE_SBIF limpiada');
   DBMS_OUTPUT.PUT_LINE('');
   
   -- -------------------------------------------------------------------------

   -- 4.3 CALCULA CUANTAS TRANSACCIONES SE VAN A PROCESAR

   -- -------------------------------------------------------------------------
   -- Lleva el calculo de transacciones para el año que solicite
   -- Se ocupa este número al final, para demostrar que se procesaron todos los datos
   SELECT COUNT(*)
   INTO v_total_registros
   FROM TRANSACCION_TARJETA_CLIENTE
   WHERE EXTRACT(YEAR FROM fecha_transaccion) = :p_periodo
     AND cod_tptran_tarjeta IN (v_tipos_trans(1), v_tipos_trans(2));
   
   DBMS_OUTPUT.PUT_LINE('Total a procesar: ' || v_total_registros);
   DBMS_OUTPUT.PUT_LINE('');
   
   -- -------------------------------------------------------------------------
   -- 4.4 VALIDO QUE EXISTAN TRANSACCIONES PARA PROCESAR
   -- -------------------------------------------------------------------------
   -- Si no hay transacciones, se ejecuta la excepción que se definió
   -- El proceso termina de forma ordenada sin mostrar errores de Oracle

   IF v_total_registros = 0 THEN
      RAISE exc_sin_transacciones;
   END IF;
   
   DBMS_OUTPUT.PUT_LINE('Procesando por grupos (mes/año/tipo)...');
   DBMS_OUTPUT.PUT_LINE('==========================================');
   
   -- -------------------------------------------------------------------------

   -- 4.5 PROCESO LOS GRUPOS (Cursor sin parámetros)

   -- -------------------------------------------------------------------------

   -- Para cada grupo de mes/año/tipo

   FOR reg_grupo IN cur_grupos LOOP
      
      -- ----------------------------------------------------------------------

      -- 4.6 INICIALIZO LOS ACUMULADORES PARA ESTE GRUPO

      -- ----------------------------------------------------------------------

      -- Cada grupo comienza con acumuladores en 0
      -- Se van sumando mientras se procesan las transacciones

      v_monto_total_mes := 0;
      v_aporte_total_mes := 0;
      
      -- se guarda la tasa de interés de este grupo para usarla después
      v_tasa_interes := reg_grupo.tasa_interes;
      
      -- Identificador del mes en formato MMyyyy
      v_mes_anno := LPAD(reg_grupo.mes, 2, '0') || reg_grupo.anno;
      
      DBMS_OUTPUT.PUT_LINE('Grupo: ' || v_mes_anno || ' - ' || 
                           reg_grupo.tipo_transaccion);
      
      -- ----------------------------------------------------------------------

      -- 4.7 PROCESO CADA TRANSACCION DEL GRUPO (Cursor con parámetros)

      -- ----------------------------------------------------------------------
      -- Para cada transacción de este grupo
      -- Se ejecuta el cursor con los parámetros del grupo: mes, año y código

      FOR reg_det IN cur_detalle(reg_grupo.mes, 
                                  reg_grupo.anno, 
                                  reg_grupo.cod_tptran_tarjeta) LOOP
         
         -- BLOQUE INTERNO para capturar errores de cada transacción
         BEGIN
            v_contador_proc := v_contador_proc + 1;  -- Cuento esta transacción
            
            -- ----------------------------------------------------------------

            -- 4.8 CARGO LOS DATOS EN EL REGISTRO

            -- ----------------------------------------------------------------

            -- Aquí se cargan todos los datos de la transacción en el registro
            -- Así los tengo organizados

            reg_detalle.numrun := reg_det.numrun;
            reg_detalle.dvrun := reg_det.dvrun;
            reg_detalle.nro_tarjeta := reg_det.nro_tarjeta;
            reg_detalle.nro_transaccion := reg_det.nro_transaccion;
            reg_detalle.fecha_transaccion := reg_det.fecha_transaccion;
            reg_detalle.tipo_transaccion := reg_grupo.tipo_transaccion;
            reg_detalle.monto_transaccion := reg_det.monto_transaccion;
            reg_detalle.tasa_interes := v_tasa_interes;
            
            -- ----------------------------------------------------------------

            -- 4.9 CALCULO EL MONTO CON INTERÉS (en PL/SQL, no en el SELECT)

            -- ----------------------------------------------------------------

            -- REGLA: El monto total es el original más el interés
            -- EJEMPLO: $100.000 con tasa 5%
            --          = $100.000 × 1.05 = $105.000
            -- Este es el monto real sobre el cual se calcula el aporte
            v_monto_con_interes := ROUND(
               reg_detalle.monto_transaccion * (1 + reg_detalle.tasa_interes)
            );
            
            reg_detalle.monto_con_interes := v_monto_con_interes;
            
            -- ----------------------------------------------------------------

            -- 4.10 BUSCAR EL PORCENTAJE SEGÚN EL TRAMO

            -- ----------------------------------------------------------------
            -- Permite buscar en la tabla el porcentaje que le corresponde a este monto
            -- REGLA: Depende del tramo donde caiga:
            --   $30K-$100K: 1% | $100K-$200K: 2% | $200K-$400K: 3%
            --   $400K-$600K: 4% | $600K-$10M: 7%
            -- Si no encuentra el tramo, lanza NO_DATA_FOUND
            SELECT porc_aporte_sbif
            INTO v_porc_aporte
            FROM TRAMO_APORTE_SBIF
            WHERE v_monto_con_interes BETWEEN tramo_inf_av_sav 
                                          AND tramo_sup_av_sav;
            
            -- ----------------------------------------------------------------

            -- 4.11 CALCULO EL APORTE QUE HAY QUE PAGAR (en PL/SQL)

            -- ----------------------------------------------------------------
            -- REGLA: Calculo el aporte multiplicando el monto por el porcentaje
            -- EJEMPLO: $105.000 con 3%
            --          = $105.000 × 0.03 = $3.150
            -- Este sería el aporte que hay que pagar a la SBIF
            v_aporte_sbif := ROUND(
               v_monto_con_interes * (v_porc_aporte / 100)
            );
            
            reg_detalle.aporte_sbif := v_aporte_sbif;
            
            -- ----------------------------------------------------------------

            -- 4.12 INSERTO EL DETALLE DE ESTA TRANSACCION

            -- ----------------------------------------------------------------

            -- Cada transacción genera UN registro en DETALLE_APORTE_SBIF


            INSERT INTO DETALLE_APORTE_SBIF (
               numrun,
               dvrun,
               nro_tarjeta,
               nro_transaccion,
               fecha_transaccion,
               tipo_transaccion,
               monto_transaccion,
               aporte_sbif
            ) VALUES (
               reg_detalle.numrun,
               reg_detalle.dvrun,
               reg_detalle.nro_tarjeta,
               reg_detalle.nro_transaccion,
               reg_detalle.fecha_transaccion,
               reg_detalle.tipo_transaccion,
               v_monto_con_interes,
               v_aporte_sbif
            );
            
            v_contador_det := v_contador_det + 1;
            
            -- ----------------------------------------------------------------

            -- 4.13 ACUMULA LOS TOTALES EN VARIABLES (no se usa SUM de SQL)

            -- --------------------------------------------------------------

            -- En lugar de depender de GROUP BY y SUM en SQL,
            -- acumulamos manualmente en las variables PL/SQL
            -- Esto permite mantener un buen control del flujo y procesamiento en PL/SQL
            v_monto_total_mes := v_monto_total_mes + v_monto_con_interes;
            v_aporte_total_mes := v_aporte_total_mes + v_aporte_sbif;
         
         -- -----------------------------------------------------------------

         -- MANEJO DE EXCEPCIONES DEL BLOQUE ANIDADO (por cada transacción)

         -- -----------------------------------------------------------------

         EXCEPTION
            -- EXCEPCIÓN PREDEFINIDA: NO_DATA_FOUND
            -- Se genera cuando el monto no cae en ningún tramo de TRAMO_APORTE_SBIF
            -- SOLUCIÓN: Se le asigna aporte 0% y se continúa con el resto
            -- PROPÓSITO: Esto permite No detener el proceso completo por una transacción sin tramo
            WHEN NO_DATA_FOUND THEN
               DBMS_OUTPUT.PUT_LINE('  *** ADVERTENCIA: Monto sin tramo SBIF');
               DBMS_OUTPUT.PUT_LINE('      Monto: $' || 
                                   TO_CHAR(v_monto_con_interes, '999,999,999'));
               DBMS_OUTPUT.PUT_LINE('      Tarjeta: ' || reg_det.nro_tarjeta);
               
               -- Le asigno aporte 0% y continúo
               v_aporte_sbif := 0;
               
               -- Inserto el registro con aporte 0
               INSERT INTO DETALLE_APORTE_SBIF (
                  numrun, dvrun, nro_tarjeta, nro_transaccion,
                  fecha_transaccion, tipo_transaccion,
                  monto_transaccion, aporte_sbif
               ) VALUES (
                  reg_det.numrun, reg_det.dvrun, reg_det.nro_tarjeta,
                  reg_det.nro_transaccion, reg_det.fecha_transaccion,
                  reg_grupo.tipo_transaccion, v_monto_con_interes, 0
               );
               
               v_contador_det := v_contador_det + 1;
               v_monto_total_mes := v_monto_total_mes + v_monto_con_interes;
               
            -- Cualquier otro error que salga
            WHEN OTHERS THEN
               DBMS_OUTPUT.PUT_LINE('  *** ERROR en trans ' || 
                                   reg_det.nro_transaccion);
               DBMS_OUTPUT.PUT_LINE('      Error: ' || SQLCODE || 
                                   ' - ' || SQLERRM);
         END;
         -- FIN DEL BLOQUE ANIDADO
         
      END LOOP;  
      
      -- ----------------------------------------------------------------------

      -- 4.14 INSERTO EL RESUMEN CON LOS TOTALES ACUMULADOS 

      -- ----------------------------------------------------------------------

      -- Después de procesar TODAS las transacciones del grupo,
      -- se inserta el resumen con los valores acumulados  en PL/SQL
      -- TRAZABILIDAD: Este resumen es la suma exacta de los detalles procesados
      -- No se calcula aparte, sino que refleja el procesamiento fila a fila

      INSERT INTO RESUMEN_APORTE_SBIF (
         mes_anno,
         tipo_transaccion,
         monto_total_transacciones,
         aporte_total_abif
      ) VALUES (
         v_mes_anno,
         reg_grupo.tipo_transaccion,
         v_monto_total_mes,
         v_aporte_total_mes
      );
      
      v_contador_res := v_contador_res + 1;
      
      DBMS_OUTPUT.PUT_LINE('  Monto total: $' || 
                          TO_CHAR(v_monto_total_mes, '999,999,999'));
      DBMS_OUTPUT.PUT_LINE('  Aporte SBIF: $' || 
                          TO_CHAR(v_aporte_total_mes, '999,999,999'));
      DBMS_OUTPUT.PUT_LINE('');
      
   END LOOP;  
   
   -- -------------------------------------------------------------------------
   -- 4.15 VALIDO Y CONFIRMO LAS TRANSACCIONES
   -- -------------------------------------------------------------------------
   DBMS_OUTPUT.PUT_LINE('==========================================');
   DBMS_OUTPUT.PUT_LINE('RESUMEN DEL PROCESO:');
   DBMS_OUTPUT.PUT_LINE('==========================================');
   DBMS_OUTPUT.PUT_LINE('Registros esperados: ' || v_total_registros);
   DBMS_OUTPUT.PUT_LINE('Registros procesados: ' || v_contador_proc);
   DBMS_OUTPUT.PUT_LINE('Detalles que inserté: ' || v_contador_det);
   DBMS_OUTPUT.PUT_LINE('Resumenes insertados: ' || v_contador_res);
   DBMS_OUTPUT.PUT_LINE('');
   
   -- Permite confirmar las transacciones cuando se procesan TODOS los registros
   -- Si falta alguno, se ejecuta ROLLBACK y no se guarda nada
   IF v_contador_proc = v_total_registros THEN
      COMMIT;
      DBMS_OUTPUT.PUT_LINE('PROCESO FINALIZADO EXITOSAMENTE');
      DBMS_OUTPUT.PUT_LINE('Transacciones confirmadas (COMMIT)');
   ELSE
      ROLLBACK;
      DBMS_OUTPUT.PUT_LINE('ERROR: Procesamiento incompleto');
      DBMS_OUTPUT.PUT_LINE('Transacciones revertidas (ROLLBACK)');
   END IF;
   
   DBMS_OUTPUT.PUT_LINE('=====================================');

-- ============================================================================

-- SECCION 5: MANEJO DE ERRORES

-- ===========================================================================
EXCEPTION
   -- --------------------------------------------------------------------------
   -- EXCEPCION: Cuando no hay transacciones
   -- --------------------------------------------------------------------------
   WHEN exc_sin_transacciones THEN
      DBMS_OUTPUT.PUT_LINE('');
      DBMS_OUTPUT.PUT_LINE('==========================================');
      DBMS_OUTPUT.PUT_LINE('ADVERTENCIA: Sin transacciones');
      DBMS_OUTPUT.PUT_LINE('==========================================');
      DBMS_OUTPUT.PUT_LINE('No hay avances ni super avances');
      DBMS_OUTPUT.PUT_LINE('para el periodo: ' || :p_periodo);
      DBMS_OUTPUT.PUT_LINE('');
      DBMS_OUTPUT.PUT_LINE('Proceso finalizado sin errores.');
      DBMS_OUTPUT.PUT_LINE('==========================================');
      
   -- --------------------------------------------------------------------------

   -- EXCEPCION DE ORACLE: Violación de FK
   -- --------------------------------------------------------------------------
   WHEN exc_fk_violation THEN
      ROLLBACK;
      DBMS_OUTPUT.PUT_LINE('');
      DBMS_OUTPUT.PUT_LINE('*** ERROR CRITICO ***');
      DBMS_OUTPUT.PUT_LINE('Violacion de integridad (FK)');
      DBMS_OUTPUT.PUT_LINE('Error: ' || SQLCODE);
      DBMS_OUTPUT.PUT_LINE('Mensaje: ' || SQLERRM);
      DBMS_OUTPUT.PUT_LINE('Transacciones revertidas (ROLLBACK)');
      
   -- --------------------------------------------------------------------------

   -- CUALQUIER OTRO ERROR QUE NO SE ESPERABA

   -- --------------------------------------------------------------------------
   WHEN OTHERS THEN
      ROLLBACK;
      DBMS_OUTPUT.PUT_LINE('');
      DBMS_OUTPUT.PUT_LINE('*** ERROR INESPERADO ***');
      DBMS_OUTPUT.PUT_LINE('Error: ' || SQLCODE);
      DBMS_OUTPUT.PUT_LINE('Mensaje: ' || SQLERRM);
      DBMS_OUTPUT.PUT_LINE('Transacciones revertidas (ROLLBACK)');
      
END;
/

-- ============================================================================

-- PASO 4: Consultas para verificar los resultados

-- ============================================================================

-- Contador de registros  insertados en ambas tablas
SELECT 'DETALLE_APORTE_SBIF' AS tabla, COUNT(*) AS cantidad
FROM DETALLE_APORTE_SBIF
UNION ALL
SELECT 'RESUMEN_APORTE_SBIF', COUNT(*)
FROM RESUMEN_APORTE_SBIF;

-- Permite ver los primeros 20 registros de DETALLE en orden

SELECT * FROM (
   SELECT numrun,
          nro_tarjeta,
          nro_transaccion,
          TO_CHAR(fecha_transaccion, 'DD/MM/YYYY') AS fecha,
          tipo_transaccion,
          monto_transaccion,
          aporte_sbif
   FROM DETALLE_APORTE_SBIF
   ORDER BY fecha_transaccion, numrun
) WHERE ROWNUM <= 20;

-- Permite ver todos los registros de RESUMEN ordenados
SELECT mes_anno,
       tipo_transaccion,
       monto_total_transacciones,
       aporte_total_sbif
FROM RESUMEN_APORTE_SBIF
ORDER BY mes_anno, tipo_transaccion;
