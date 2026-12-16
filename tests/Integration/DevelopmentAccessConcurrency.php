<?php
// Run explicitly from the project root and only against the official development database.
// Each worker has its own SQL session. Each writer rolls back its role and product fixtures.
require 'vendor/autoload.php';
$app=require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$db=Illuminate\Support\Facades\DB::connection('sqlsrv');
$cfg=$db->getConfig();
if (($cfg['host']??null)!=='192.168.100.11'||($cfg['database']??null)!=='Dashboard_DB') throw new Exception('Unexpected target');

use Illuminate\Support\Facades\DB;
$size=(int)getenv('RAGA_AUDIT_SESSIONS');
if(!in_array($size,[10,25,50,100],true))throw new RuntimeException('Unexpected wave size');
$actor=(int)$db->table('Users')->where('UserName','test_map')->value('UserID');
$menu=(int)$db->table('Menu')->whereRaw("TRIM('/' FROM Url) COLLATE Latin1_General_100_BIN2=N'commerce/products'")->where('IsActive',1)->where('IsVisible',1)->value('MenuID');
$party=(int)$db->table('CrmParties')->where('IsActive',1)->where(fn($q)=>$q->whereNull('CommercialRole')->orWhere('CommercialRole','<>','SALES_AGENT'))->orderBy('PartyID')->value('PartyID');
if(!$actor||!$menu||!$party)throw new RuntimeException('Missing controlled fixture prerequisites');
$codes=['COMMERCE_PRODUCT_CREATE','COMMERCE_PRODUCT_MANAGE_SHOP','COMMERCE_GIFT_EDIT','COMMERCE_DISCOUNT_EDIT'];
$ids=$db->table('Permissions')->whereIn('PermissionCode',$codes)->pluck('PermissionID');
if(count($ids)!==count($codes))throw new RuntimeException('Missing test permission');
$permKey=implode(',',$ids->all());
$snapshot=static function($c):string {
    $tables=['Roles'=>'RoleID','UserRoles'=>'UserRoleID','RolePermissions'=>'RolePermissionID','Permissions'=>'PermissionID','RoleMenus'=>'RoleMenuID','CommerceProducts'=>'ProductID','CommerceProductPackagingLevels'=>'ProductID, Position'];
    $all=[];
    foreach($tables as $table=>$order){
        $all[$table]=$c->selectOne("SELECT COUNT_BIG(*) AS n,CONVERT(varchar(64),HASHBYTES('SHA2_256',(SELECT * FROM dbo.[$table] ORDER BY $order FOR JSON PATH, INCLUDE_NULL_VALUES)),2) AS digest FROM dbo.[$table]");
    }
    return json_encode($all,JSON_THROW_ON_ERROR);
};
$get=static function($c,$actor):array {
    $out=array_column($c->select('EXEC dbo.sp_GetUserPermissions @UserID = ?',[$actor]),'PermissionCode');sort($out);return $out;
};
$baseline=$get($db,$actor);
if(array_intersect($baseline,$codes))throw new RuntimeException('Test account already has writer permissions');
$before=$snapshot($db);
DB::purge('sqlsrv');
$children=[];
for($i=0;$i<$size;$i++){
    [$parent,$child]=stream_socket_pair(STREAM_PF_UNIX,STREAM_SOCK_STREAM,STREAM_IPPROTO_IP);
    $pid=pcntl_fork();
    if($pid===-1)throw new RuntimeException('Unable to allocate independent session');
    if($pid===0){
        fclose($parent);
        foreach($children as $prior)fclose($prior);
        $c=DB::connection('sqlsrv');
        $writer=$i%10===0;
        try{
            $spid=(int)$c->selectOne('SELECT @@SPID AS sid')->sid;
            stream_set_timeout($child,35);
            fwrite($child,"READY\n");
            if(trim((string)fgets($child))!=='GO')throw new RuntimeException('Synchronization failed');
            $start=microtime(true);
            if($writer){
                $c->beginTransaction();
                try{
                    $tag='A234_'.bin2hex(random_bytes(6));
                    $role=$c->selectOne('EXEC dbo.sp_InsertRole @RoleName=?,@Description=?,@CreateUser=?',[$tag,'Rollback concurrency fixture',$actor]);
                    if(!(int)($role->Success??0))throw new RuntimeException('Role setup failed');
                    foreach([
                        ['EXEC dbo.sp_SaveRoleMenus @RoleID=?,@MenuIDs=?,@ModifyUser=?',[$role->RoleID,(string)$menu,$actor]],
                        ['EXEC dbo.sp_SaveRolePermissions @RoleID=?,@PermissionIDs=?,@ModifyUser=?',[$role->RoleID,$permKey,$actor]],
                        ['EXEC dbo.sp_SaveRoleUsers @RoleID=?,@UserIDs=?,@ModifyUser=?',[$role->RoleID,(string)$actor,$actor]],
                    ] as [$statement,$args])if(!(int)($c->selectOne($statement,$args)->Success??0))throw new RuntimeException('Temporary grant did not apply');
                    $active=$get($c,$actor);
                    if(array_diff($codes,$active))throw new RuntimeException('Writer cannot see its transactional grant');
                    $visible=$c->selectOne("SELECT dbo.fn_CommerceProductHasAccess(?,N'COMMERCE_PRODUCT_VIEW') AS allowed",[$actor])->allowed;
                    if((int)$visible)throw new RuntimeException('Unexpected VIEW grant');
                    $product=$c->selectOne('EXEC dbo.sp_SaveCommerceProduct NULL,?,?,?,NULL,NULL,NULL,NULL,NULL,1,?',[$party,$tag,$tag,$actor]);
                    if(!(int)($product->ProductID??0))throw new RuntimeException('Authorized product creation failed');
                    $visibility=$c->selectOne('EXEC dbo.sp_SetCommerceProductShopVisibility @ProductID=?,@Featured=1,@Recent=1,@ExpectedFeatured=0,@ExpectedRecent=1,@Actor=?',[$product->ProductID,$actor]);
                    if((int)($visibility->Applied??0)!==1)throw new RuntimeException('Independently authorized visibility update failed');
                    usleep(25000);
                    if(!(int)($c->selectOne('EXEC dbo.sp_SaveRolePermissions @RoleID=?,@PermissionIDs=?,@ModifyUser=?',[$role->RoleID,'',$actor])->Success??0))throw new RuntimeException('Revocation failed');
                    if($get($c,$actor)!==$baseline)throw new RuntimeException('Revocation failed inside transaction');
                    $flag=$c->selectOne("SELECT dbo.fn_CommerceProductHasAccess(?,N'COMMERCE_PRODUCT_CREATE') AS allowed",[$actor])->allowed;
                    if((int)$flag)throw new RuntimeException('Revoked CREATE still active');
                }finally{
                    if($c->transactionLevel())$c->rollBack();
                }
            }else{
                for($read=0;$read<3;$read++){
                    if($get($c,$actor)!==$baseline)throw new RuntimeException('A reader observed uncommitted or unexpected permissions');
                    usleep(10000);
                }
            }
            $result=['spid'=>$spid,'writer'=>$writer,'ms'=>round((microtime(true)-$start)*1000,1),'ok'=>true];
        }catch(Throwable $e){
            fwrite($child,"ERROR\n");
            $result=['spid'=>$spid??null,'writer'=>$writer,'ok'=>false,'error'=>$e->getMessage()];
        }
        fwrite($child,json_encode($result,JSON_THROW_ON_ERROR)."\n");
        fclose($child);
        DB::purge('sqlsrv');
        exit($result['ok']?0:1);
    }
    fclose($child);
    stream_set_timeout($parent,40);
    $children[$pid]=$parent;
}
$ready=true;
foreach($children as $pipe){$line=trim((string)fgets($pipe));if($line!=='READY')$ready=false;}
foreach($children as $pipe){fwrite($pipe,$ready?"GO\n":"STOP\n");}
$results=[];
foreach($children as $pid=>$pipe){
    $line=trim((string)fgets($pipe));
    if($line==='ERROR')$line=trim((string)fgets($pipe));
    $result=json_decode($line,true);
    $results[]=$result??['ok'=>false,'error'=>'No session result'];
    fclose($pipe);
    pcntl_waitpid($pid,$status);
}
$end=$snapshot(DB::connection('sqlsrv'));
$failed=array_values(array_filter($results,fn($r)=>!$r['ok']));
$spids=array_values(array_unique(array_filter(array_column($results,'spid'))));
$ms=array_column($results,'ms');sort($ms);
echo json_encode(['sessions'=>$size,'unique_spids'=>count($spids),'readers'=>count(array_filter($results,fn($r)=>isset($r['writer'])&&!$r['writer'])),
    'writers'=>count(array_filter($results,fn($r)=>!empty($r['writer']))),'snapshot_equal'=>$end===$before,
    'p50_ms'=>$ms===[]?null:$ms[(int)ceil(count($ms)*0.5)-1],'p95_ms'=>$ms===[]?null:$ms[(int)ceil(count($ms)*0.95)-1],
    'max_ms'=>$ms===[]?null:max($ms),'failures'=>$failed],JSON_THROW_ON_ERROR).PHP_EOL;
if(!$ready||$failed||count($spids)!==$size||$end!==$before)exit(1);

