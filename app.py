"""Local course dashboard. Use a restricted MySQL role account, never root.
Install requirements.txt; configure SHOP_DB_HOST/PORT/USER/PASSWORD and run.
This server binds only to loopback. It is not an Internet deployment server.
"""
import datetime,decimal,json,os,secrets
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse,parse_qs
import pymysql

ROOT=Path(__file__).parent
PORT=int(os.environ.get('SHOP_HTTP_PORT','8765'))
TOKEN=secrets.token_urlsafe(32)
DB=dict(host=os.environ.get('SHOP_DB_HOST','127.0.0.1'),
        port=int(os.environ.get('SHOP_DB_PORT','3306')),
        user=os.environ.get('SHOP_DB_USER',''),password=os.environ.get('SHOP_DB_PASSWORD',''),
        database='university_super_shop',autocommit=True,connect_timeout=5,
        read_timeout=15,write_timeout=15,cursorclass=pymysql.cursors.DictCursor)

def query(db,sql,args=None):
    with db.cursor() as c:
        c.execute(sql,args);data=c.fetchall()
        while c.nextset():pass
        return data

def identity(db):
    roles=query(db,'SELECT CURRENT_ROLE() AS roles')[0]['roles']
    for role in ['shop_admin','shop_manager','shop_cashier']:
        if role in roles:return role.removeprefix('shop_')
    raise PermissionError('Use an account with an active shop_cashier, shop_manager or shop_admin role')

def integer(value,name,signed=False):
    if isinstance(value,bool) or not isinstance(value,int) or abs(value)>2147483647 or (not signed and value<=0) or (signed and value==0):
        raise ValueError(name+' must be '+('a nonzero' if signed else 'a positive')+' integer')
    return value

def text(value,name,limit):
    if not isinstance(value,str) or not value.strip() or len(value.strip())>limit:
        raise ValueError(name+' is required (maximum '+str(limit)+' characters)')
    return value.strip()

def encode(value):
    if isinstance(value,decimal.Decimal):return str(value)
    if isinstance(value,(datetime.date,datetime.datetime)):return value.isoformat()
    raise TypeError(type(value).__name__)

class Handler(BaseHTTPRequestHandler):
    def log_message(self,fmt,*args):pass  # Do not log cart bodies or database credentials.
    def reply(self,status,data,content_type='application/json; charset=utf-8'):
        payload=data if isinstance(data,bytes) else json.dumps(data,default=encode).encode()
        self.send_response(status)
        self.send_header('Content-Type',content_type)
        self.send_header('Content-Length',str(len(payload)))
        self.send_header('Cache-Control','no-store')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('X-Frame-Options','DENY')
        self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
        self.end_headers();self.wfile.write(payload)
    def dispatch(self,post=False):
        host=self.headers.get('Host','')
        if host not in [f'127.0.0.1:{PORT}',f'localhost:{PORT}']:
            return self.reply(403,{'error':'Invalid local host'})
        parts=urlparse(self.path)
        if not post and parts.path=='/':
            return self.reply(200,(ROOT/'index.html').read_bytes(),'text/html; charset=utf-8')
        if not parts.path.startswith('/api/'):return self.reply(404,{'error':'Not found'})
        try:
            if post:
                if self.headers.get('Origin')!='http://'+host or self.headers.get('X-Shop-CSRF')!=TOKEN:
                    raise PermissionError('Reload this local dashboard before submitting')
                if self.headers.get_content_type()!='application/json':raise ValueError('JSON required')
                size=int(self.headers.get('Content-Length','0'))
                if not 0<size<=16384:raise ValueError('Invalid request size')
                payload=json.loads(self.rfile.read(size))
                if not isinstance(payload,dict):raise ValueError('JSON object required')
            with pymysql.connect(**DB) as db:
                role=identity(db)
                if not post:
                    if parts.path=='/api/session':return self.reply(200,{'role':role,'csrf':TOKEN})
                    if parts.path=='/api/dashboard':
                        data={'role':role,'catalog':query(db,'SELECT p.product_id,p.barcode,p.product_name,p.sale_price,v.sellable_units,p.reorder_level FROM products p JOIN v_stock_levels v USING(product_id) ORDER BY p.product_id'),
                              'receipts':query(db,'SELECT * FROM v_receipt_lines ORDER BY sold_at DESC,sale_id DESC,sale_line_id LIMIT 100')}
                        if role!='cashier':
                            data.update(batches=query(db,'SELECT * FROM v_batch_dashboard ORDER BY batch_id'),
                                reorder=query(db,'SELECT * FROM v_reorder_suggestions ORDER BY suggested_order DESC,product_id'),
                                profit=query(db,'SELECT * FROM v_product_gross_profit ORDER BY product_id'),
                                movements=query(db,'SELECT * FROM stock_movements ORDER BY movement_id DESC LIMIT 100'),
                                audit=query(db,'SELECT * FROM shop_audit_log ORDER BY audit_id DESC LIMIT 100'),
                                reconciliation=query(db,'SELECT * FROM v_stock_reconciliation WHERE difference<>0'))
                        return self.reply(200,data)
                    if parts.path=='/api/receipt':
                        ref=parse_qs(parts.query).get('ref',[''])[0]
                        return self.reply(200,query(db,'SELECT * FROM v_receipt_lines WHERE receipt_no=%s ORDER BY sale_line_id',(ref,)))
                    return self.reply(404,{'error':'Unknown API'})
                if parts.path=='/api/sale':
                    ref=text(payload.get('reference'),'Receipt reference',50)
                    cart=payload.get('cart')
                    if not isinstance(cart,list) or not 1<=len(cart)<=100:raise ValueError('Cart must have 1 to 100 lines')
                    clean=[{'product_id':integer(x.get('product_id'),'Product'), 'quantity':integer(x.get('quantity'),'Quantity')} for x in cart if isinstance(x,dict)]
                    if len(clean)!=len(cart):raise ValueError('Invalid cart line')
                    query(db,'CALL record_sale(%s,%s,@shop_sale)',(ref,json.dumps(clean)))
                    return self.reply(200,{'message':'Sale recorded','receipt':query(db,'SELECT * FROM v_receipt_lines WHERE receipt_no=%s ORDER BY sale_line_id',(ref,))})
                if parts.path=='/api/return':
                    ref=text(payload.get('reference'),'Return reference',50)
                    disposition=payload.get('disposition')
                    if disposition not in ['RESTOCK','DISCARD']:raise ValueError('Choose RESTOCK or DISCARD')
                    query(db,'CALL record_return(%s,%s,%s,%s,%s)',(ref,integer(payload.get('line_id'),'Sale line'),integer(payload.get('quantity'),'Quantity'),disposition,text(payload.get('reason'),'Reason',200)))
                    return self.reply(200,{'message':'Return recorded'})
                if role=='cashier':raise PermissionError('Manager role required')
                if parts.path=='/api/dispose':
                    category=payload.get('category')
                    if category not in ['EXPIRED','DAMAGED','OTHER']:raise ValueError('Choose a disposal category')
                    query(db,'CALL dispose_stock(%s,%s,%s,%s,%s)',(text(payload.get('reference'),'Reference',50),integer(payload.get('batch_id'),'Batch'),integer(payload.get('quantity'),'Quantity'),category,text(payload.get('reason'),'Reason',200)))
                elif parts.path=='/api/adjust':
                    query(db,'CALL adjust_stock(%s,%s,%s,%s)',(text(payload.get('reference'),'Reference',50),integer(payload.get('batch_id'),'Batch'),integer(payload.get('delta'),'Correction',True),text(payload.get('reason'),'Reason',200)))
                elif parts.path=='/api/price':
                    price=decimal.Decimal(str(payload.get('price')))
                    if not price.is_finite() or price<=0 or price>decimal.Decimal('99999999.99') or price.as_tuple().exponent < -2:
                        raise ValueError('Price must be positive with at most two decimal places')
                    query(db,'CALL change_product_price(%s,%s)',(integer(payload.get('product_id'),'Product'),str(price)))
                else:return self.reply(404,{'error':'Unknown API'})
                self.reply(200,{'message':'Change recorded and audited'})
        except PermissionError as e:self.reply(403,{'error':str(e)})
        except (ValueError,KeyError,decimal.InvalidOperation,TypeError) as e:self.reply(400,{'error':str(e)})
        except pymysql.MySQLError as e:
            if e.args[0] in [1045,2003,2013]:self.reply(503,{'error':'Database connection unavailable. Check the local server configuration.'})
            elif e.args[0] in [1142,1370]:self.reply(403,{'error':'Your database role does not permit this operation.'})
            elif e.args[0]==1062:self.reply(409,{'error':'Reference already exists. Check the saved receipt before retrying.'})
            elif e.args[0]==1644:self.reply(422,{'error':str(e.args[1])})
            elif e.args[0] in [1205,1213]:self.reply(409,{'error':'Stock was busy. Refresh and check the reference before retrying.'})
            else:self.reply(500,{'error':'Database operation failed. Verify that the V2 migration is installed.'})
    def do_GET(self):self.dispatch()
    def do_POST(self):self.dispatch(True)

if __name__=='__main__':
    if not DB['user']:raise SystemExit('Set SHOP_DB_USER to a restricted MySQL account first.')
    with pymysql.connect(**DB) as connection:print('Active shop role:',identity(connection))
    print(f'University Super Shop: http://127.0.0.1:{PORT}')
    ThreadingHTTPServer(('127.0.0.1',PORT),Handler).serve_forever()
