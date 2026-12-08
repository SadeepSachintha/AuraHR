<?php
/**
 * AuraHR SaaS Backend Proxy for local XAMPP / Apache environments.
 * Enforces JWT authentication, tenant isolation, RBAC, and TLS verification.
 */

// 1. Load Local Environment Configuration
$env = [];
$envFile = dirname(__DIR__) . '/.env';
if (file_exists($envFile)) {
    $lines = file($envFile, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);
    foreach ($lines as $line) {
        $line = trim($line);
        if ($line === '' || strpos($line, '#') === 0) continue;
        $parts = explode('=', $line, 2);
        if (count($parts) === 2) {
            $env[trim($parts[0])] = trim($parts[1]);
        }
    }
}

function getEnvSetting($key, $env) {
    if (isset($env[$key]) && $env[$key] !== '') return $env[$key];
    $val = getenv($key);
    return $val !== false ? $val : '';
}

$supabaseUrl = rtrim(getEnvSetting('SUPABASE_URL', $env), '/');
$supabaseKey = getEnvSetting('SUPABASE_SERVICE_KEY', $env);
$allowedOriginsRaw = getEnvSetting('ALLOWED_ORIGINS', $env);
$allowDemoReset = getEnvSetting('ALLOW_DEMO_RESET', $env) === 'true';

// 2. Strict CORS Headers
$allowedOrigins = array_filter(array_map('trim', explode(',', $allowedOriginsRaw)));
if (empty($allowedOrigins)) {
    $allowedOrigins = ['http://localhost:5173', 'http://127.0.0.1:5173'];
}
$origin = isset($_SERVER['HTTP_ORIGIN']) ? trim($_SERVER['HTTP_ORIGIN']) : '';
if ($origin !== '' && in_array($origin, $allowedOrigins, true)) {
    header("Access-Control-Allow-Origin: $origin");
}
header("Vary: Origin");
header("Access-Control-Allow-Headers: Content-Type, Authorization, X-Company-ID");
header("Access-Control-Allow-Methods: GET, POST, OPTIONS");
header("Content-Type: application/json");
header("Cache-Control: no-store");

if ($_SERVER['REQUEST_METHOD'] === 'OPTIONS') {
    http_response_code(204);
    exit;
}

if (!$supabaseUrl || !$supabaseKey) {
    http_response_code(500);
    echo json_encode(["error" => "Server configuration error."]);
    exit;
}

// 3. Helper Function to call Supabase REST/Auth API with TLS verification
function supabaseRequest($url, $method, $apiKey, $body = null, $extraHeaders = [], $bearerToken = null) {
    $ch = curl_init($url);
    $authSecret = $bearerToken !== null ? $bearerToken : $apiKey;
    $headers = [
        "apikey: $apiKey",
        "Authorization: Bearer $authSecret",
        "Content-Type: application/json",
        "Prefer: return=representation"
    ];
    foreach ($extraHeaders as $h) {
        $headers[] = $h;
    }

    curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
    curl_setopt($ch, CURLOPT_CUSTOMREQUEST, $method);
    curl_setopt($ch, CURLOPT_HTTPHEADER, $headers);
    curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, true);
    curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 2);

    if ($body !== null) {
        curl_setopt($ch, CURLOPT_POSTFIELDS, json_encode($body));
    }

    $response = curl_exec($ch);
    $httpCode = curl_getinfo($ch, CURLINFO_HTTP_CODE);
    curl_close($ch);

    return [
        "status" => $httpCode,
        "data" => json_decode($response, true)
    ];
}

function getRequestHeadersLower() {
    $headers = [];
    if (function_exists('getallheaders')) {
        $raw = getallheaders();
        foreach ($raw as $k => $v) {
            $headers[strtolower($k)] = $v;
        }
    } else {
        foreach ($_SERVER as $name => $value) {
            if (substr($name, 0, 5) === 'HTTP_') {
                $key = strtolower(str_replace('_', '-', substr($name, 5)));
                $headers[$key] = $value;
            }
        }
    }
    return $headers;
}

function normalizeRole($role) {
    $r = strtolower(trim((string)$role));
    if ($r === 'super_admin' || $r === 'super admin') return 'super_admin';
    if ($r === 'hr_specialist' || $r === 'hr specialist') return 'hr_specialist';
    if ($r === 'department_manager' || $r === 'department manager') return 'department_manager';
    if ($r === 'employee') return 'employee';
    return 'hr_specialist';
}

function calculateDistance($lat1, $lon1, $lat2, $lon2) {
    $earthRadius = 6371000;
    $dLat = deg2rad($lat2 - $lat1);
    $dLon = deg2rad($lon2 - $lon1);
    $a = sin($dLat / 2) * sin($dLat / 2) +
         cos(deg2rad($lat1)) * cos(deg2rad($lat2)) *
         sin($dLon / 2) * sin($dLon / 2);
    $c = 2 * atan2(sqrt($a), sqrt(1 - $a));
    return $earthRadius * $c;
}

// 4. Authenticate Bearer JWT & Derive Tenant Context
$reqHeaders = getRequestHeadersLower();
$authHeader = isset($reqHeaders['authorization']) ? trim($reqHeaders['authorization']) : '';
$requestedCompanyId = isset($reqHeaders['x-company-id']) ? trim($reqHeaders['x-company-id']) : '';

if (stripos($authHeader, 'Bearer ') !== 0) {
    http_response_code(401);
    echo json_encode(["error" => "Missing or invalid Authorization header."]);
    exit;
}

$token = trim(substr($authHeader, 7));
if ($token === '') {
    http_response_code(401);
    echo json_encode(["error" => "Missing bearer token."]);
    exit;
}

$authRes = supabaseRequest("$supabaseUrl/auth/v1/user", 'GET', $supabaseKey, null, [], $token);
if ($authRes['status'] !== 200 || !is_array($authRes['data']) || empty($authRes['data']['id'])) {
    http_response_code(401);
    echo json_encode(["error" => "Invalid or expired authentication token."]);
    exit;
}

$user = $authRes['data'];
$userId = $user['id'];
$userEmail = isset($user['email']) ? $user['email'] : 'authenticated-user';
$appMeta = isset($user['app_metadata']) && is_array($user['app_metadata']) ? $user['app_metadata'] : [];

$companyId = isset($appMeta['company_id']) ? (string)$appMeta['company_id'] : '';
$role = isset($appMeta['role']) ? normalizeRole($appMeta['role']) : '';
$empId = isset($appMeta['emp_id']) ? (string)$appMeta['emp_id'] : null;
$dept = isset($appMeta['dept']) ? (string)$appMeta['dept'] : null;

$memberRes = supabaseRequest(
    "$supabaseUrl/rest/v1/tenant_memberships?user_id=eq." . urlencode($userId) . "&select=company_id,role,emp_id,dept",
    'GET',
    $supabaseKey
);
if ($memberRes['status'] === 200 && is_array($memberRes['data']) && !empty($memberRes['data'])) {
    $m = $memberRes['data'][0];
    if (!empty($m['company_id'])) $companyId = $m['company_id'];
    if (!empty($m['role'])) $role = normalizeRole($m['role']);
    if (!empty($m['emp_id'])) $empId = $m['emp_id'];
    if (!empty($m['dept'])) $dept = $m['dept'];
}

if ($companyId === '') {
    http_response_code(403);
    echo json_encode(["error" => "User is not assigned to an authorized tenant."]);
    exit;
}

if ($requestedCompanyId !== '' && $requestedCompanyId !== $companyId) {
    http_response_code(403);
    echo json_encode(["error" => "Cross-tenant access denied."]);
    exit;
}

if ($role === '') {
    $role = 'hr_specialist';
}

$isAdmin = ($role === 'super_admin' || $role === 'hr_specialist');
$isManagerOrAdmin = ($isAdmin || $role === 'department_manager');

$route = isset($_GET['route']) ? trim($_GET['route']) : '';
$route = explode('/', $route)[0];

$method = $_SERVER['REQUEST_METHOD'];
$rawInput = file_get_contents('php://input');
$bodyData = ($rawInput !== '' && $rawInput !== false) ? json_decode($rawInput, true) : null;

if ($method === 'POST' && !is_array($bodyData) && $route !== 'reset') {
    http_response_code(400);
    echo json_encode(["error" => "Invalid JSON request body."]);
    exit;
}

try {
    switch ($route) {
        case 'employees':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/employees?company_id=eq." . urlencode($companyId) . "&order=id.asc";
                if ($role === 'employee' && $empId) {
                    $url .= "&id=eq." . urlencode($empId);
                } elseif ($role === 'department_manager') {
                    $targetDept = $dept ?: 'Engineering';
                    $url .= "&dept=eq." . urlencode($targetDept);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                $data = $res['data'];
                if ($role === 'department_manager' && is_array($data)) {
                    foreach ($data as &$emp) {
                        $emp['salary'] = 0;
                        $emp['allowance'] = 0;
                        $emp['epf_no'] = 'MASKED';
                    }
                    unset($emp);
                }
                http_response_code($res['status']);
                echo json_encode($data);
            } elseif ($method === 'POST') {
                if (!$isAdmin) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden: admin privileges required."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/employees";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'attendance':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/attendance?company_id=eq." . urlencode($companyId) . "&order=id.asc";
                if ($role === 'employee' && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if ($role === 'employee' && $empId && (!isset($bodyData['emp_id']) || $bodyData['emp_id'] !== $empId)) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden: cannot modify another employee attendance."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;

                $isClockIn = isset($bodyData['clock_in']) && !empty($bodyData['clock_in']) && (!isset($bodyData['clock_out']) || empty($bodyData['clock_out']));
                if ($isClockIn) {
                    $lat = isset($bodyData['latitude']) ? floatval($bodyData['latitude']) : null;
                    $lng = isset($bodyData['longitude']) ? floatval($bodyData['longitude']) : null;

                    if (($lat === null || $lng === null) && isset($bodyData['location']) && is_string($bodyData['location'])) {
                        if (preg_match('/\((-?\d+\.\d+),\s*(-?\d+\.\d+)\)/', $bodyData['location'], $matches)) {
                            $lat = floatval($matches[1]);
                            $lng = floatval($matches[2]);
                        }
                    }

                    if ($lat !== null && $lng !== null) {
                        $empUrl = "$supabaseUrl/rest/v1/employees?id=eq." . urlencode($bodyData['emp_id']) . "&company_id=eq." . urlencode($companyId) . "&select=home_office_lat,home_office_lng,geofence_radius_meters";
                        $empRes = supabaseRequest($empUrl, 'GET', $supabaseKey);
                        if ($empRes['status'] === 200 && !empty($empRes['data'])) {
                            $employee = $empRes['data'][0];
                            if (isset($employee['home_office_lat']) && isset($employee['home_office_lng'])) {
                                $distance = calculateDistance(
                                    $lat,
                                    $lng,
                                    floatval($employee['home_office_lat']),
                                    floatval($employee['home_office_lng'])
                                );
                                $allowedRadius = isset($employee['geofence_radius_meters']) ? intval($employee['geofence_radius_meters']) : 200;
                                if ($distance > $allowedRadius) {
                                    http_response_code(400);
                                    echo json_encode([
                                        "success" => false,
                                        "error" => "Geofence violation: You are " . round($distance) . "m away from the office. Required within " . $allowedRadius . "m."
                                    ]);
                                    exit;
                                }
                            }
                        }
                    }
                }

                if (isset($bodyData['id'])) {
                    $url = "$supabaseUrl/rest/v1/attendance?id=eq." . urlencode($bodyData['id']) . "&company_id=eq." . urlencode($companyId);
                    $res = supabaseRequest($url, 'PATCH', $supabaseKey, $bodyData);
                } else {
                    $url = "$supabaseUrl/rest/v1/attendance";
                    $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData);
                }
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'devices':
            if ($method === 'GET') {
                if (!$isAdmin && !$empId) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $url = "$supabaseUrl/rest/v1/mobile_devices?company_id=eq." . urlencode($companyId) . "&order=id.asc";
                if (!$isAdmin && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isAdmin && $empId && (!isset($bodyData['emp_id']) || $bodyData['emp_id'] !== $empId)) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/mobile_devices";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'leaves':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/leaves?company_id=eq." . urlencode($companyId) . "&order=created_at.asc";
                if ($role === 'employee' && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isManagerOrAdmin) {
                    if (!$empId || !isset($bodyData['emp_id']) || $bodyData['emp_id'] !== $empId) {
                        http_response_code(403);
                        echo json_encode(["error" => "Forbidden."]);
                        exit;
                    }
                    $bodyData['status'] = 'Pending';
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/leaves";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'claims':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/claims?company_id=eq." . urlencode($companyId) . "&order=created_at.asc";
                if ($role === 'employee' && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isManagerOrAdmin) {
                    if (!$empId || !isset($bodyData['emp_id']) || $bodyData['emp_id'] !== $empId) {
                        http_response_code(403);
                        echo json_encode(["error" => "Forbidden."]);
                        exit;
                    }
                    $bodyData['status'] = 'Pending';
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/claims";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'payslips':
            if ($method === 'GET') {
                if (!$isAdmin && !$empId) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $url = "$supabaseUrl/rest/v1/payslips?company_id=eq." . urlencode($companyId) . "&order=created_at.asc";
                if (!$isAdmin && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isAdmin) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden: admin privileges required."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $delUrl = "$supabaseUrl/rest/v1/payslips?company_id=eq." . urlencode($companyId) . "&emp_id=eq." . urlencode($bodyData['emp_id']) . "&month=eq." . urlencode($bodyData['month']);
                supabaseRequest($delUrl, 'DELETE', $supabaseKey);

                $url = "$supabaseUrl/rest/v1/payslips";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'projects':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/projects?company_id=eq." . urlencode($companyId) . "&order=id.asc";
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isManagerOrAdmin) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/projects";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'tasks':
            if ($method === 'GET') {
                $empFilter = isset($_GET['emp_id']) ? trim($_GET['emp_id']) : '';
                if (strpos($empFilter, 'eq.') === 0) {
                    $empFilter = substr($empFilter, 3);
                }

                $url = "$supabaseUrl/rest/v1/tasks?company_id=eq." . urlencode($companyId);
                if ($role === 'employee' && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                } elseif ($empFilter !== '') {
                    if (!preg_match('/^[A-Za-z0-9_-]{1,64}$/', $empFilter)) {
                        http_response_code(400);
                        echo json_encode(["error" => "Invalid emp_id filter."]);
                        exit;
                    }
                    $url .= "&emp_id=eq." . urlencode($empFilter);
                }
                $url .= "&order=id.asc";
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isManagerOrAdmin && (!$empId || !isset($bodyData['emp_id']) || $bodyData['emp_id'] !== $empId)) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/tasks";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'kpis':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/kpis?company_id=eq." . urlencode($companyId);
                if (!$isAdmin && $empId) {
                    $url .= "&emp_id=eq." . urlencode($empId);
                }
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isAdmin) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden: admin privileges required."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/kpis";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'audit_logs':
            if ($method === 'GET') {
                if ($role !== 'super_admin') {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden: Super Admin required."]);
                    exit;
                }
                $url = "$supabaseUrl/rest/v1/audit_logs?company_id=eq." . urlencode($companyId) . "&order=timestamp.desc&limit=500";
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                $sanitizedLog = [
                    "timestamp" => gmdate('c'),
                    "operator" => $userEmail,
                    "action_type" => substr((string)($bodyData['action_type'] ?? 'System'), 0, 64),
                    "details" => substr((string)($bodyData['details'] ?? ''), 0, 2000),
                    "ip_address" => $_SERVER['REMOTE_ADDR'] ?? 'unknown',
                    "company_id" => $companyId
                ];
                $url = "$supabaseUrl/rest/v1/audit_logs";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $sanitizedLog);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'rosters':
            if ($method === 'GET') {
                $url = "$supabaseUrl/rest/v1/rosters?company_id=eq." . urlencode($companyId) . "&order=date.asc";
                $res = supabaseRequest($url, 'GET', $supabaseKey);
                http_response_code($res['status']);
                echo json_encode($res['data']);
            } elseif ($method === 'POST') {
                if (!$isManagerOrAdmin) {
                    http_response_code(403);
                    echo json_encode(["error" => "Forbidden."]);
                    exit;
                }
                $bodyData['company_id'] = $companyId;
                $url = "$supabaseUrl/rest/v1/rosters";
                $res = supabaseRequest($url, 'POST', $supabaseKey, $bodyData, ["Prefer: resolution=merge-duplicates"]);
                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        case 'reset':
            if ($method === 'POST') {
                if ($role !== 'super_admin' || !$allowDemoReset) {
                    http_response_code(403);
                    echo json_encode(["error" => "Demo reset is disabled in this environment."]);
                    exit;
                }

                $entities = ['tasks', 'projects', 'kpis', 'payslips', 'claims', 'leaves', 'attendance', 'employees'];
                foreach ($entities as $entity) {
                    $delUrl = "$supabaseUrl/rest/v1/$entity?company_id=eq." . urlencode($companyId);
                    supabaseRequest($delUrl, 'DELETE', $supabaseKey);
                }

                $defaultEmployees = [
                    [ "id" => "EMP001", "name" => "Kasun Silva", "email" => "kasun.s@aurahr.io", "role" => "Senior Software Engineer", "dept" => "Engineering", "salary" => 135000, "allowance" => 25000, "phone" => "+94 77 123 4567", "epf_no" => "EPF/2349/E01", "avatar" => "https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?auto=format&fit=crop&q=80&w=100&h=100", "status" => "online", "company_id" => $companyId ],
                    [ "id" => "EMP002", "name" => "Dilini Fernando", "email" => "dilini.f@aurahr.io", "role" => "Lead UI/UX Designer", "dept" => "Product", "salary" => 120000, "allowance" => 15000, "phone" => "+94 77 987 6543", "epf_no" => "EPF/2349/E02", "avatar" => "https://images.unsplash.com/photo-1534528741775-53994a69daeb?auto=format&fit=crop&q=80&w=100&h=100", "status" => "online", "company_id" => $companyId ],
                    [ "id" => "EMP003", "name" => "Fathima Rizna", "email" => "rizna.f@aurahr.io", "role" => "HR Operations Manager", "dept" => "Human Resources", "salary" => 110000, "allowance" => 10000, "phone" => "+94 71 555 4321", "epf_no" => "EPF/2349/HR01", "avatar" => "https://images.unsplash.com/photo-1567532939604-b6b5b0db2604?auto=format&fit=crop&q=80&w=100&h=100", "status" => "offline", "company_id" => $companyId ],
                    [ "id" => "EMP004", "name" => "Roshan Perera", "email" => "roshan.p@aurahr.io", "role" => "Marketing Specialist", "dept" => "Marketing", "salary" => 85000, "allowance" => 8000, "phone" => "+94 72 333 4444", "epf_no" => "EPF/2349/M04", "avatar" => "https://images.unsplash.com/photo-1500648767791-00dcc994a43e?auto=format&fit=crop&q=80&w=100&h=100", "status" => "offline", "company_id" => $companyId ],
                    [ "id" => "EMP005", "name" => "Sajith de Silva", "email" => "sajith.d@aurahr.io", "role" => "Senior Accountant", "dept" => "Finance", "salary" => 105000, "allowance" => 12000, "phone" => "+94 77 444 8888", "epf_no" => "EPF/2349/F05", "avatar" => "https://images.unsplash.com/photo-1472099645785-5658abf4ff4e?auto=format&fit=crop&q=80&w=100&h=100", "status" => "online", "company_id" => $companyId ]
                ];
                supabaseRequest("$supabaseUrl/rest/v1/employees", 'POST', $supabaseKey, $defaultEmployees);

                $defaultProjects = [
                    [ "id" => "P-1", "name" => "Aura Web Portal v2.0", "status" => "Active", "deadline" => "2026-08-15", "progress" => 68, "company_id" => $companyId ],
                    [ "id" => "P-2", "name" => "Mobile Biometric Engine", "status" => "Active", "deadline" => "2026-07-20", "progress" => 45, "company_id" => $companyId ],
                    [ "id" => "P-3", "name" => "Compliance & Payroll Audit", "status" => "Completed", "deadline" => "2026-06-30", "progress" => 100, "company_id" => $companyId ]
                ];
                supabaseRequest("$supabaseUrl/rest/v1/projects", 'POST', $supabaseKey, $defaultProjects);

                $defaultTasks = [
                    [ "id" => "T-1", "project_id" => "P-1", "emp_id" => "EMP001", "title" => "Migrate Portal to React & Tailwind CSS", "status" => "in-progress", "due_date" => "2026-07-05", "company_id" => $companyId ],
                    [ "id" => "T-2", "project_id" => "P-1", "emp_id" => "EMP002", "title" => "Implement Glassmorphism Dark Mode Styling", "status" => "completed", "due_date" => "2026-06-28", "company_id" => $companyId ],
                    [ "id" => "T-3", "project_id" => "P-3", "emp_id" => "EMP005", "title" => "Verify Sri Lankan EPF/ETF compliance math", "status" => "todo", "due_date" => "2026-07-10", "company_id" => $companyId ],
                    [ "id" => "T-4", "project_id" => "P-2", "emp_id" => "EMP001", "title" => "Resolve GPS accuracy & geofence validation lag", "status" => "in-progress", "due_date" => "2026-06-25", "company_id" => $companyId ]
                ];
                supabaseRequest("$supabaseUrl/rest/v1/tasks", 'POST', $supabaseKey, $defaultTasks);

                $defaultKpis = [
                    [ "emp_id" => "EMP001", "title" => "Complete Core HR Web modules", "completion" => 85, "score" => 4.5, "feedback" => "Excellent progress in mobile interface integrations.", "company_id" => $companyId ],
                    [ "emp_id" => "EMP002", "title" => "Redesign employee self service views", "completion" => 100, "score" => 4.8, "feedback" => "Stunning layout revisions; users love the glassmorphism approach.", "company_id" => $companyId ],
                    [ "emp_id" => "EMP003", "title" => "Update legal policy manuals", "completion" => 60, "score" => 3.9, "feedback" => "Good drafts, requires finishing compliance chapters.", "company_id" => $companyId ],
                    [ "emp_id" => "EMP004", "title" => "Launch marketing campaign", "completion" => 40, "score" => 3.5, "feedback" => "Need higher engagement on social channels.", "company_id" => $companyId ],
                    [ "emp_id" => "EMP005", "title" => "Complete auditing sheets", "completion" => 90, "score" => 4.2, "feedback" => "Very meticulous financial calculation logs.", "company_id" => $companyId ]
                ];
                $res = supabaseRequest("$supabaseUrl/rest/v1/kpis", 'POST', $supabaseKey, $defaultKpis);

                http_response_code($res['status']);
                echo json_encode(["success" => $res['status'] < 300]);
            }
            break;

        default:
            http_response_code(404);
            echo json_encode(["error" => "API route not found."]);
            break;
    }
} catch (Exception $e) {
    error_log("AuraHR API Error: " . $e->getMessage());
    http_response_code(500);
    echo json_encode(["error" => "Internal server error."]);
}
