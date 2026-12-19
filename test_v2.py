"""Integration tests. Run ONLY on an empty disposable MySQL server.
Never drops a database. Refuses to run if university_super_shop already exists.
Set SHOP_TEST_PORT to the dedicated test server, never the working shop server.
"""
import os,json,sys,threading,uuid
from pathlib import Path
from decimal import Decimal
import pymysql

ROOT=Path(__file__).parent
CONFIG=dict(host='127.0.0.1',port=int(os.environ.get('SHOP_TEST_PORT','33417')),
            user=os.environ.get('SHOP_TEST_USER','root'),password=os.environ.get('SHOP_TEST_PASSWORD',''),
            autocommit=True,cursorclass=pymysql.cursors.DictCursor)

def run_script(db,path):
    delimiter=';';buffer=[]
    with db.cursor() as c:
        for line in path.read_text(encoding='utf-8-sig').splitlines():
            if line.strip().upper().startswith('DELIMITER '):
                assert not ''.join(buffer).strip();delimiter=line.split()[1];continue
            if line.lstrip().startswith('--') or not line.strip():continue
            buffer.append(line)
            text='\n'.join(buffer).strip()
            if text.endswith(delimiter):
                c.execute(text[:-len(delimiter)])
                while c.nextset():pass
                buffer=[]
    assert not ''.join(buffer).strip()

def query(db,sql,args=None):
    with db.cursor() as c:
        c.execute(sql,args);rows=c.fetchall()
        while c.nextset():pass
        return rows

def expect_error(db,sql,args=None,code=None):
    try:query(db,sql,args)
    except pymysql.MySQLError as e:
        if code:assert e.args[0]==code,e
        return str(e)
    raise AssertionError('Expected rejection: '+sql)

def main():
    db=pymysql.connect(**CONFIG)
    assert not query(db,"SHOW DATABASES LIKE 'university_super_shop'"),'Use an empty disposable server'
    report=[]
    def passed(s):report.append(s);print('PASS',s)
    run_script(db,(ROOT/'sql/university_super_shop.sql') if (ROOT/'sql').is_dir() else ROOT/'university_super_shop.sql')
    run_script(db,(ROOT/'sql/demo.sql') if (ROOT/'sql').is_dir() else ROOT/'demo.sql')
    baseline=query(db,'SELECT * FROM stock_batches ORDER BY batch_id')
    run_script(db,ROOT/'upgrade_v2.sql')
    assert query(db,'SELECT * FROM stock_batches ORDER BY batch_id')==baseline
    assert not query(db,'SELECT * FROM v_stock_reconciliation WHERE difference<>0')
    assert query(db,"SELECT DISTINCT kind FROM stock_movements")==[{'kind':'OPENING'}]
    passed('Existing data preserved and opening ledger reconciles')
    profit=query(db,'SELECT SUM(gross_profit) AS profit FROM v_product_gross_profit')[0]['profit']
    assert profit==Decimal('9.20'),profit
    passed('Restock reverses cost; discarded return retains cost; gross profit 9.20')
    n=query(db,'SELECT COUNT(*) n FROM stock_movements')[0]['n']
    expect_error(db,"CALL record_sale('FAIL-CART',JSON_ARRAY(JSON_OBJECT('product_id',1,'quantity',1),JSON_OBJECT('product_id',4,'quantity',999)),@s)",code=1644)
    assert query(db,'SELECT COUNT(*) n FROM stock_movements')[0]['n']==n
    assert not query(db,"SELECT * FROM sales WHERE receipt_no='FAIL-CART'")
    passed('Failed multi-product sale rolls back stock, receipt and ledger')
    query(db,"CALL record_sale('V2-SALE',JSON_ARRAY(JSON_OBJECT('product_id',4,'quantity',2)),@s)")
    assert query(db,"SELECT kind FROM stock_movements ORDER BY movement_id DESC LIMIT 1")[0]['kind']=='SALE'
    line=query(db,"SELECT sale_line_id FROM v_receipt_lines WHERE receipt_no='V2-SALE'")[0]['sale_line_id']
    query(db,"CALL record_return('V2-RESTOCK',%s,1,'RESTOCK','Sealed package')",(line,))
    assert query(db,"SELECT kind FROM stock_movements ORDER BY movement_id DESC LIMIT 1")[0]['kind']=='RETURN_RESTOCK'
    count=query(db,'SELECT COUNT(*) n FROM stock_movements')[0]['n']
    query(db,"CALL record_return('V2-DISCARD',%s,1,'DISCARD','Damaged return')",(line,))
    assert query(db,'SELECT COUNT(*) n FROM stock_movements')[0]['n']==count
    expect_error(db,"CALL record_return('V2-OVER',%s,1,'RESTOCK','Too many')",(line,),1644)
    passed('Successful sales/restocks are classified; discard return does not inflate stock')
    query(db,"CALL dispose_stock('EXPIRED-1',1,1,'EXPIRED','Expiry review')")
    before=query(db,'SELECT * FROM stock_movements ORDER BY movement_id')
    expect_error(db,"CALL dispose_stock('EXPIRED-1',1,1,'EXPIRED','Duplicate')",code=1062)
    assert query(db,'SELECT * FROM stock_movements ORDER BY movement_id')==before
    expect_error(db,"CALL dispose_stock('NOT-EXPIRED',3,1,'EXPIRED','Invalid date')",code=1644)
    expect_error(db,"CALL dispose_stock('TOO-MANY',1,99,'EXPIRED','Too many')",code=1644)
    passed('Disposal validates expiry, quantity and duplicate reference atomically')
    outcomes=[]
    barrier=threading.Barrier(2)
    def dispose_competitor(ref):
        other=pymysql.connect(**CONFIG,database='university_super_shop')
        barrier.wait()
        try:query(other,"CALL dispose_stock(%s,1,2,'EXPIRED','Concurrent disposal')",(ref,));outcomes.append('ok')
        except pymysql.MySQLError as e:outcomes.append(e.args[0])
        finally:other.close()
    workers=[threading.Thread(target=dispose_competitor,args=(x,)) for x in ['RACE-A','RACE-B']]
    for t in workers:t.start()
    for t in workers:t.join()
    assert sorted(map(str,outcomes))==['1644','ok'],outcomes
    assert query(db,'SELECT qty_available FROM stock_batches WHERE batch_id=1')[0]['qty_available']==0
    passed('Concurrent disposal commits once without negative stock')
    query(db,"CALL adjust_stock('ADJUST-1',6,-1,'Cycle count')")
    query(db,"CALL adjust_stock('ADJUST-2',6,1,'Count rechecked')")
    expect_error(db,"CALL adjust_stock('ADJUST-BAD',6,999,'Too high')",code=1644)
    passed('Signed corrections enforce original batch capacity')
    old=query(db,'SELECT unit_price FROM sale_lines ORDER BY sale_line_id')
    query(db,'CALL change_product_price(1,7.00)')
    assert query(db,'SELECT unit_price FROM sale_lines ORDER BY sale_line_id')==old
    assert query(db,"SELECT * FROM shop_audit_log WHERE object_type='product'")
    expect_error(db,'UPDATE stock_batches SET unit_cost=99 WHERE batch_id=2',code=1644)
    passed('Price changes are audited; historic sale price and batch cost protected')
    assert not query(db,'SELECT * FROM v_stock_reconciliation WHERE difference<>0')
    reorder=query(db,'SELECT * FROM v_reorder_suggestions WHERE product_id=4')[0]
    assert reorder['suggested_order']>=0 and reorder['target_units']>=10
    passed('Reorder recommendations and all ledger balances reconcile')
    passwords={name:uuid.uuid4().hex for name in ['cashier','manager','admin']}
    for name,password in passwords.items():
        query(db,f"CREATE USER 'v2_{name}'@'localhost' IDENTIFIED WITH mysql_native_password BY %s",(password,))
        query(db,f"GRANT 'shop_{name}' TO 'v2_{name}'@'localhost'")
        query(db,f"SET DEFAULT ROLE 'shop_{name}' TO 'v2_{name}'@'localhost'")
    cash=pymysql.connect(**{**CONFIG,'user':'v2_cashier','password':passwords['cashier']},database='university_super_shop')
    query(cash,'SELECT * FROM v_stock_levels')
    expect_error(cash,'CALL change_product_price(1,1)',code=1370)
    expect_error(cash,'SELECT * FROM shop_audit_log',code=1142)
    expect_error(cash,'UPDATE stock_batches SET qty_available=0 WHERE batch_id=3',code=1142)
    query(cash,"CALL record_sale('CASHIER-SALE',JSON_ARRAY(JSON_OBJECT('product_id',4,'quantity',1)),@s)")
    passed('Cashier may checkout but cannot change prices, audit or edit stock directly')
    manager=pymysql.connect(**{**CONFIG,'user':'v2_manager','password':passwords['manager']},database='university_super_shop')
    query(manager,'SELECT * FROM v_product_gross_profit')
    query(manager,'CALL change_product_price(1,6)')
    expect_error(manager,'DELETE FROM stock_movements',code=1142)
    passed('Manager inherits checkout and reporting but cannot delete history')
    # Private local test configuration is ignored by Git and omitted from bundles.
    (ROOT/'.v2_test_account.json').write_text(json.dumps({'user':'v2_manager','password':passwords['manager'],'port':CONFIG['port']}),encoding='utf-8')
    for con in [cash,manager,db]:con.close()
    (ROOT/'V2_TEST_RESULTS.json').write_text(json.dumps({'server':'MySQL 8.0.46 isolated disposable instance','passed':report},indent=2),encoding='utf-8')
    print(len(report),'integration groups passed')

if __name__=='__main__':main()
